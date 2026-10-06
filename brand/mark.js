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
// with the HEIGHT, and below 28 px the cuts open up (a wider joint, a deeper
// slot) so the V and the tooth still read. The tooth is never dropped. The distance between the V tip and the slot, the
// edge, is the variable that carries state.
//
//   n   joint width       0.2175 h   (36 / 165.5 in the artwork)
//   top V depth           0.353 h
//   slot height           0.145 h
//   edge (default)        h − top − slot ≈ 0.50 h

const RATIO = { n: 36 / 165.5, top: 58.5 / 165.5, bottom: 24 / 165.5 };
const SMALL = 28; // px: below this height, the open cut

/** SVG path for a w × h mark with the joint at `cx` (default: centre). */
function slabPath({ w = 540, h = 270, n, top, bottom, cx } = {}) {
  n ??= h * RATIO.n;
  top ??= h * RATIO.top;
  bottom ??= h * RATIO.bottom;
  cx ??= w / 2;
  const a = cx - n / 2, b = cx + n / 2;
  const f = (v) => +v.toFixed(2);
  return `M0 0H${f(a)}L${f(cx)} ${f(top)}L${f(b)} 0H${f(w)}V${f(h)}H${f(b)}V${f(h - bottom)}L${f(cx)} ${f(h)}L${f(a)} ${f(h - bottom)}V${f(h)}H0Z`;
}

/** The mark recalibrated for a box of w × h pixels: the joint follows the
 *  height, the blocks take the width, small sizes get the open cut. */
function responsive(w, h, overrides = {}) {
  const small = h < SMALL;
  const n = small ? Math.max(4, h * 0.3) : h * RATIO.n;
  const top = small ? h * 0.42 : h * RATIO.top;
  const bottom = small ? h * 0.3 : h * RATIO.bottom;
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
if (!still) document.documentElement.classList.add("anim");

/** Titles marked .stretch open from condensed to wide as they come into view. */
addEventListener("DOMContentLoaded", () => {
  const io = new IntersectionObserver((entries) => {
    for (const e of entries) if (e.isIntersecting) { e.target.classList.add("in"); io.unobserve(e.target); }
  }, { threshold: 0.4 });
  document.querySelectorAll(".stretch").forEach((el) => io.observe(el));
});

/** The mark split at the joint into its left and right halves, for bars
 *  whose joint follows progress. */
function splitPaths({ w, h, n, top, bottom, cx }) {
  const a = cx - n / 2, b = cx + n / 2;
  const f = (v) => +v.toFixed(2);
  const low = `V${f(h)}L${f(a)} ${f(h - bottom)}`;
  const lowR = `V${f(h - bottom)}L${f(cx)} ${f(h)}`;
  return [
    `M0 0H${f(a)}L${f(cx)} ${f(top)}${low}V${f(h)}H0Z`,
    `M${f(cx)} ${f(top)}L${f(b)} 0H${f(w)}V${f(h)}H${f(b)}${lowR}Z`,
  ];
}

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
 *   progress="0…1"            the joint moves along the bar with the progress
 */
class MSlab extends HTMLElement {
  static observedAttributes = ["edge", "variant", "rec", "progress"];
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
    this.style.setProperty("--notch", `${shape.n}px`);
    const prog = this.getAttribute("progress");
    if (prog !== null) {
      const p = Math.max(0, Math.min(1, +prog));
      shape.cx = shape.n / 2 + p * (w - shape.n);
      const [left, right] = splitPaths(shape);
      this.path.setAttribute("d", left);
      this.tip.setAttribute("d", right);
      // The value rides just before the joint; when it would run into the
      // first label it moves to just after it instead.
      const [, first, value] = this.children;
      if (value) {
        const gap = 8, lw = value.offsetWidth;
        let x = shape.cx - shape.n / 2 - gap - lw;
        if (first && x < first.offsetLeft + first.offsetWidth + gap) x = Math.min(shape.cx + shape.n / 2 + gap, w - lw - 4);
        this.style.setProperty("--value-x", `${x.toFixed(1)}px`);
      }
      return;
    }
    // Recording: the cuts close into a full red rectangle (see .rec styles).
    if (this.hasAttribute("rec")) { shape.top = 0; shape.bottom = 0; }
    this.path.setAttribute("d", slabPath(shape));
    this.tip.setAttribute("d", "");
  }
}
if (!customElements.get("m-slab")) customElements.define("m-slab", MSlab);

// <m-slider>: the same contract as <input type=range> (value, min, max,
// step, "input" events), drawn as a wide glass bar.
class MSlider extends HTMLElement {
  connectedCallback() {
    if (this.ready) return;
    this.ready = true;
    this.min = +this.getAttribute("min"); this.max = +this.getAttribute("max");
    this.step = +this.getAttribute("step") || 0.01;
    this._v = +this.getAttribute("value");
    this.setAttribute("role", "slider");
    this.setAttribute("tabindex", "0");
    this.setAttribute("aria-label", this.getAttribute("label"));
    this.setAttribute("aria-valuemin", this.min); this.setAttribute("aria-valuemax", this.max);
    this.innerHTML = `<div class="dots">${"<i></i>".repeat(9)}</div><div class="fill"></div><i class="handle"></i><span class="label">${this.getAttribute("label")}</span><span class="value"></span>`;
    this.fill = this.querySelector(".fill"); this.out = this.querySelector(".value");
    this.handle = this.querySelector(".handle"); this.label = this.querySelector(".label");
    const fromPointer = (e) => {
      const r = this.getBoundingClientRect();
      this.set(this.min + Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)) * (this.max - this.min), true);
    };
    this.addEventListener("pointerdown", (e) => { this.setPointerCapture(e.pointerId); fromPointer(e); this.focus(); });
    this.addEventListener("pointermove", (e) => { if (this.hasPointerCapture(e.pointerId)) fromPointer(e); });
    this.addEventListener("keydown", (e) => {
      const big = e.shiftKey ? 10 : 1;
      const moves = { ArrowRight: this.step * big, ArrowUp: this.step * big, ArrowLeft: -this.step * big, ArrowDown: -this.step * big };
      if (e.key in moves) { e.preventDefault(); this.set(this._v + moves[e.key], true); }
      if (e.key === "Home") { e.preventDefault(); this.set(this.min, true); }
      if (e.key === "End") { e.preventDefault(); this.set(this.max, true); }
    });
    this.render();
    new ResizeObserver(() => this.render()).observe(this);
  }
  get value() { return this._v; }
  set value(v) { this.set(+v, false); }
  set(v, user) {
    const snapped = Math.round((Math.min(this.max, Math.max(this.min, v)) - this.min) / this.step) * this.step + this.min;
    this._v = +snapped.toFixed(4);
    if (this.ready) this.render();
    if (user) this.dispatchEvent(new Event("input", { bubbles: true }));
  }
  render() {
    // The fill runs to the value with the handle line just inside it; when
    // that would cross the label, the line waits at the left edge instead.
    const p = (this._v - this.min) / (this.max - this.min);
    const w = this.clientWidth;
    const end = p * w;
    this.fill.style.width = `${end}px`;
    const labelEnd = this.label.offsetLeft + this.label.offsetWidth + 10;
    const x = end - 14;
    const digits = this.step >= 1 ? 0 : this.step < 0.01 ? 3 : 2;
    this.out.textContent = `${this._v.toFixed(digits)}${this.getAttribute("unit") || ""}`;
    // The handle also stops short of the value at the right end.
    const valueStart = this.out.offsetLeft - 12;
    this.handle.style.left = `${x < labelEnd ? 9 : Math.min(x, valueStart)}px`;
    this.setAttribute("aria-valuenow", this._v);
  }
}
if (!customElements.get("m-slider")) customElements.define("m-slider", MSlider);
