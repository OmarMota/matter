// Matter mark, as a system. A classic script (works from file://): it
// defines RATIO, slabPath, responsive, toothPath, cutsPath, depthsForEdge,
// slabSVG, still, loop, voice and the <m-slab> element.
//
// Two blocks and a joint (the artwork in Figma, "Work in Context" 317:209).
// The joint is n wide: a V cut down from the top, and at the bottom a slot
// with a tooth hanging in it, its tip on the baseline. Both points aim down:
// it comes in from the top and drops through.
//
// Responsive: the width is free (only the blocks stretch), the joint scales
// with the HEIGHT, and below 28 px the tooth is dropped and the cuts open up
// so the mark still reads. The distance between the V tip and the slot, the
// edge, is the variable that carries state.
//
//   n   joint width       0.2175 h   (36 / 165.5 in the artwork)
//   top V depth           0.353 h
//   slot height           0.145 h
//   edge (default)        h − top − slot ≈ 0.50 h

const RATIO = { n: 36 / 165.5, top: 58.5 / 165.5, bottom: 24 / 165.5 };
const SMALL = 28; // px: below this height, the small cut

/** SVG path for a w × h mark with the joint at `cx` (default: centre). */
function slabPath({ w = 540, h = 270, n, top, bottom, cx, small } = {}) {
  n ??= h * RATIO.n;
  top ??= h * RATIO.top;
  bottom ??= h * RATIO.bottom;
  cx ??= w / 2;
  const a = cx - n / 2, b = cx + n / 2;
  const f = (v) => +v.toFixed(2);
  if (small) {
    // Small cut: a plain slot, no tooth, so the bottom stays open.
    return `M0 0H${f(a)}L${f(cx)} ${f(top)}L${f(b)} 0H${f(w)}V${f(h)}H${f(b)}V${f(h - bottom)}H${f(a)}V${f(h)}H0Z`;
  }
  return `M0 0H${f(a)}L${f(cx)} ${f(top)}L${f(b)} 0H${f(w)}V${f(h)}H${f(b)}V${f(h - bottom)}L${f(cx)} ${f(h)}L${f(a)} ${f(h - bottom)}V${f(h)}H0Z`;
}

/** The mark recalibrated for a box of w × h pixels: the joint follows the
 *  height, the blocks take the width, small sizes get the open cut. */
function responsive(w, h, overrides = {}) {
  const small = h < SMALL;
  const n = small ? Math.max(4, h * 0.3) : h * RATIO.n;
  const top = small ? h * 0.45 : h * RATIO.top;
  const bottom = small ? h * 0.24 : h * RATIO.bottom;
  return { w, h, n, top, bottom, small, ...overrides };
}

/** The tooth alone (for the recording state, drawn in red). */
function toothPath({ w = 540, h = 270, n, bottom, cx } = {}) {
  n ??= h * RATIO.n; bottom ??= h * RATIO.bottom; cx ??= w / 2;
  return `M${cx - n / 2} ${h - bottom}L${cx + n / 2} ${h - bottom}L${cx} ${h}Z`;
}

/** The holes only (V and the two slot triangles), for cut tiles. */
function cutsPath({ w = 100, h = 100, n, top, bottom, cx } = {}) {
  n ??= h * RATIO.n; top ??= h * RATIO.top; bottom ??= h * RATIO.bottom; cx ??= w / 2;
  const a = cx - n / 2, b = cx + n / 2;
  return `M${a} 0L${cx} ${top}L${b} 0Z M${a} ${h - bottom}L${a} ${h}L${cx} ${h}Z M${b} ${h - bottom}L${b} ${h}L${cx} ${h}Z`;
}

/** Depths for a given edge (gap between the tips), keeping the top/bottom balance. */
function depthsForEdge(h, edge) {
  const free = Math.max(0, h - edge);
  const share = RATIO.top / (RATIO.top + RATIO.bottom);
  return { top: free * share, bottom: free * (1 - share) };
}

/** <svg> string for a slab. */
function slabSVG(opts = {}, attrs = "") {
  const { w = 540, h = 270 } = opts;
  return `<svg viewBox="0 0 ${w} ${h}" ${attrs}><path d="${slabPath(opts)}"/></svg>`;
}

const still = matchMedia("(prefers-reduced-motion: reduce)").matches;

/** A 30 fps loop that stops for reduced motion. */
function loop(fn) {
  if (still) { fn(0, true); return; }
  let last = 0;
  const tick = (t) => {
    requestAnimationFrame(tick);
    if (t - last < 33) return;
    last = t;
    fn(t / 1000, false);
  };
  requestAnimationFrame(tick);
}

/** A voice-like level 0…1 for demos. */
const voice = (s) => Math.max(0, Math.min(1, Math.sin(s * 2.1) * 0.45 + Math.sin(s * 5.3) * 0.28 + Math.sin(s * 13) * 0.1 + 0.3));

/**
 * <m-slab> — the mark as a container. Children are laid out left and right
 * of the tips; the slab redraws at any size. Attributes:
 *   variant="solid|outline"   chalk slab with black text, or a hairline
 *   edge="0…1"                gap between V tip and slot, as a share of the height
 *   rec                       recording: a full red rectangle, text in white
 */
class MSlab extends HTMLElement {
  static observedAttributes = ["edge", "variant", "rec"];
  connectedCallback() {
    if (!this.svg) {
      this.svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
      this.svg.setAttribute("aria-hidden", "true");
      this.path = document.createElementNS("http://www.w3.org/2000/svg", "path");
      this.tip = document.createElementNS("http://www.w3.org/2000/svg", "path");
      this.svg.append(this.path, this.tip);
      this.prepend(this.svg);
      new ResizeObserver(() => this.draw()).observe(this);
    }
    this.draw();
  }
  attributeChangedCallback() { this.draw(); }
  draw() {
    if (!this.svg) return;
    const w = this.clientWidth, h = this.clientHeight;
    if (!w || !h) return;
    const edgeAttr = this.getAttribute("edge");
    const shape = responsive(w, h);
    if (edgeAttr !== null && !shape.small) Object.assign(shape, depthsForEdge(h, Math.max(0, Math.min(1, +edgeAttr)) * h));
    this.svg.setAttribute("viewBox", `0 0 ${w} ${h}`);
    this.path.setAttribute("d", slabPath(shape));
    // Recording: the cuts close into a full red rectangle (see .rec styles).
    if (this.hasAttribute("rec")) { shape.top = 0; shape.bottom = 0; }
    this.path.setAttribute("d", slabPath(shape));
    this.tip.setAttribute("d", "");
    this.style.setProperty("--notch", `${shape.n}px`);
  }
}
if (!customElements.get("m-slab")) customElements.define("m-slab", MSlab);
