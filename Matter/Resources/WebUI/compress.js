// Matter — Compress page. A PDF (polls /api/pdf/state and renders the
// advisor's cards, see PDFCompressionAdvisor.swift) or images (polls
// /api/img/state: three web levels, JPEG or AVIF), whichever was loaded last.
// A Word document arrives as a PDF job with a `source`: converting, then the
// converted PDF takes the Original card's place and can be saved as it is.

const ui = {
  mode: "none",
  format: localStorage.getItem("matter.compress.format") || "jpeg",
  image: 0,
  page: 1,
  target: localStorage.getItem("matter.compress.target") || "",
  gray: localStorage.getItem("matter.compress.gray") === "1",
  state: null,
  signature: "",
};

const INTENTS = {
  print: "PRINT",
  screen: "SCREEN & EMAIL",
  smallest: "SMALLEST",
  target: "FITS TARGET",
  quality: "QUALITY",
  web: "WEB",
};

document.documentElement.setAttribute("data-theme", localStorage.getItem("matter.theme") || "dark");
document.querySelectorAll("[data-icon]").forEach(el => { el.innerHTML = icon(el.dataset.icon); });

const $ = (id) => document.getElementById(id);

// ---------- Formatting ----------

function formatBytes(bytes) {
  if (bytes >= 1048576) return `${(bytes / 1048576).toFixed(bytes >= 10485760 ? 0 : 1)} MB`;
  return `${Math.max(1, Math.round(bytes / 1024))} KB`;
}

function saving(size, original) {
  if (!original || size >= original) return "";
  return `−${Math.round((1 - size / original) * 100)}%`;
}

function escapeHTML(s) {
  return String(s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

function showToast(message) {
  const el = document.createElement("div");
  el.className = "toast"; el.textContent = message;
  $("toastHost").appendChild(el);
  setTimeout(() => el.remove(), 2200);
}

// ---------- State ----------

async function refresh() {
  try {
    ui.mode = (await fetch("/api/compress/mode").then(r => r.json())).mode;
    if (ui.mode === "images") {
      ui.state = await fetch(`/api/img/state?format=${ui.format}`).then(r => r.json());
    } else {
      const query = new URLSearchParams({ target: ui.target, gray: ui.gray ? "1" : "0" });
      ui.state = await fetch(`/api/pdf/state?${query}`).then(r => r.json());
    }
  } catch { return; }
  const s = ui.state;
  const signature = JSON.stringify([ui.mode, s, ui.page, ui.image, ui.format]);
  if (signature !== ui.signature) {
    ui.signature = signature;
    render();
  }
}

function schedule() {
  const busy = !ui.state || ui.state.running || ui.state.source?.state === "converting" || ui.mode === "none";
  setTimeout(async () => { await refresh(); schedule(); }, busy ? 500 : 1500);
}

// ---------- Rendering ----------

function render() {
  const images = ui.mode === "images" && ui.state.files?.length;
  $("formatToggle").hidden = !images;
  $("targetControl").hidden = !!images;
  $("grayToggle").hidden = !!images;
  $("thumbs").hidden = true;
  if (images) { renderImages(ui.state); return; }

  const s = ui.state;
  if (s.source && !s.file) { renderConversion(s.source); return; }
  const hasFile = !!s.file;
  $("emptyState").hidden = hasFile;
  $("results").hidden = !hasFile;
  $("fileChip").hidden = !hasFile;
  $("pager").hidden = !hasFile || s.file.pages < 2;
  $("grayToggle").classList.toggle("active", ui.gray);
  $("allLevels").hidden = !hasFile;
  if (!hasFile) return;

  ui.page = Math.min(Math.max(1, ui.page), s.file.pages);
  const pages = `${s.file.pages} ${s.file.pages === 1 ? "PAGE" : "PAGES"}`;
  $("fileChip").innerHTML = s.source
    ? `<span class="cz-file-name">${escapeHTML(s.source.name)}</span><span class="cz-meta">WORD → PDF · ${pages}</span>`
    : `<span class="cz-file-name">${escapeHTML(s.file.name)}</span><span class="cz-meta">${formatBytes(s.file.size)} · ${pages}</span>`;
  $("pageLabel").textContent = `${ui.page} / ${s.file.pages}`;

  renderNotice(s);
  renderCards(s);
  renderAllLevels(s);
}

// A Word document still converting, or one that couldn't be read.
function renderConversion(source) {
  $("emptyState").hidden = true;
  $("results").hidden = false;
  $("fileChip").hidden = false;
  $("pager").hidden = true;
  $("allLevels").hidden = true;
  $("fileChip").innerHTML = `<span class="cz-file-name">${escapeHTML(source.name)}</span>
    <span class="cz-meta">${formatBytes(source.size)} · WORD</span>`;

  const notice = $("notice");
  notice.className = "cz-notice";
  if (source.state === "failed") {
    notice.classList.add("cz-notice--error");
    notice.innerHTML = `${icon("info")}<span><strong>Matter can't open this Word document.</strong>
      It may be password-protected or damaged. Open it in Word or Pages, save a copy without a password, then drop the copy here.
      <button class="cz-notice-action" id="chooseAgain">Choose Another File…</button></span>`;
    notice.title = source.error || "";
    notice.hidden = false;
    $("chooseAgain").addEventListener("click", choose);
    $("cards").innerHTML = "";
    return;
  }
  notice.hidden = true;
  $("cards").innerHTML = `
    <div class="cz-card cz-card--original"><div class="cz-preview loading"></div>
      <div class="cz-body"><span class="cz-meta">CONVERTING TO PDF…</span>
      <div class="cz-spec">Reading text, header, footer and lists.</div></div></div>`;
}

function renderNotice(s) {
  const notice = $("notice");
  notice.className = "cz-notice";
  notice.title = "";
  let html = "";
  if (s.missingTools.length) {
    html = `Missing <strong>${s.missingTools.join(" and ")}</strong>. Install with <span class="cz-meta">brew install ghostscript qpdf</span>, then reopen the PDF.`;
  } else if (s.nothingToGain) {
    html = "<strong>This PDF is already compact.</strong> No level makes it meaningfully smaller, so there's nothing worth trading quality for.";
  } else if (s.targetUnreachable) {
    const smallest = Math.min(...s.presets.filter(p => p.size).map(p => p.size));
    html = `<strong>No level reaches ${escapeHTML(ui.target)} MB.</strong> The smallest is ${formatBytes(smallest)}${ui.gray ? "" : " — try allowing black &amp; white"}.`;
  }
  const fonts = s.source?.substitutions || [];
  if (fonts.length) {
    const swaps = fonts.map(f => `${escapeHTML(f.from)} isn't installed here, so the text is set in ${escapeHTML(f.to)}`).join("; ");
    const note = `${swaps}: lines and page breaks can fall differently than in Word.`;
    html = html ? `${html} ${note}` : `<strong>Converted on this Mac.</strong> ${note}`;
  }
  notice.innerHTML = html;
  notice.hidden = !html;
}

function renderCards(s) {
  const host = $("cards");
  if (s.running) {
    const done = s.presets.filter(p => p.status !== "running").length;
    host.innerHTML = originalCard(s) + [0, 1, 2].map(() => `
      <div class="cz-card"><div class="cz-preview loading"></div>
        <div class="cz-body"><span class="cz-meta">COMPRESSING… ${done}/${s.presets.length}</span></div></div>`).join("");
    wireLoupes();
    return;
  }

  // From Word with nothing worth compressing: the converted PDF is the pick.
  const pick = s.cards.find(c => c.fitsTarget)?.presetID
    ?? s.cards.find(c => c.intent === "screen")?.presetID
    ?? s.cards[0]?.presetID
    ?? (s.source ? "original" : undefined);

  host.innerHTML = originalCard(s, pick === "original") + s.cards.map(card => `
    <div class="cz-card ${card.presetID === pick ? "cz-card--pick" : ""}">
      ${preview(card.presetID)}
      <div class="cz-body">
        <div class="cz-intent">
          <span class="cz-meta">${INTENTS[card.intent] || ""}</span>
          ${card.intent === "screen" ? `<span class="cz-badge">RECOMMENDED</span>` : ""}
          ${card.fitsTarget ? `<span class="cz-badge">≤ ${escapeHTML(ui.target)} MB</span>` : ""}
        </div>
        <div class="cz-size-row">
          <span class="cz-size">${formatBytes(card.size)}</span>
          <span class="cz-saving">${saving(card.size, s.file.size)}</span>
        </div>
        <div class="cz-spec">${escapeHTML(card.spec)}</div>
        <button class="cz-save" data-save="${card.presetID}">${icon("download")} Save…</button>
      </div>
    </div>`).join("");

  host.querySelectorAll("[data-save]").forEach(btn => btn.addEventListener("click", () => save(btn.dataset.save)));
  wireLoupes();
}

function originalCard(s, pick = false) {
  if (s.source) {
    return `
    <div class="cz-card cz-card--original ${pick ? "cz-card--pick" : ""}">
      ${preview("original")}
      <div class="cz-body">
        <div class="cz-intent"><span class="cz-meta">PDF FROM WORD</span>${pick ? `<span class="cz-badge">RECOMMENDED</span>` : ""}</div>
        <div class="cz-size-row"><span class="cz-size">${formatBytes(s.file.size)}</span><span class="cz-saving">${s.file.pages} ${s.file.pages === 1 ? "page" : "pages"}</span></div>
        <div class="cz-spec">As converted, nothing compressed.</div>
        <button class="cz-save" data-save="original">${icon("download")} Save PDF…</button>
      </div>
    </div>`;
  }
  return `
    <div class="cz-card cz-card--original">
      ${preview("original")}
      <div class="cz-body">
        <span class="cz-meta">ORIGINAL</span>
        <div class="cz-size-row"><span class="cz-size">${formatBytes(s.file.size)}</span></div>
        <div class="cz-spec">Hover any page to compare up close.</div>
      </div>
    </div>`;
}

function preview(id) {
  const version = encodeURIComponent(`${ui.state.file.name}-${ui.state.file.size}`);
  const src = `/api/pdf/preview/${id}?page=${ui.page}&v=${version}`;
  return `<div class="cz-preview loading"><img src="${src}" alt="" onload="this.parentElement.classList.remove('loading')"><div class="cz-loupe"></div></div>`;
}

function wireLoupes() {
  document.querySelectorAll(".cz-preview").forEach(box => {
    const img = box.querySelector("img");
    const loupe = box.querySelector(".cz-loupe");
    if (!img || !loupe) return;
    box.addEventListener("mousemove", (e) => {
      if (!img.naturalWidth) return;
      const imgRect = img.getBoundingClientRect();
      const boxRect = box.getBoundingClientRect();
      const zoom = 3;
      const x = e.clientX - imgRect.left, y = e.clientY - imgRect.top;
      loupe.style.left = `${e.clientX - boxRect.left}px`;
      loupe.style.top = `${e.clientY - boxRect.top}px`;
      loupe.style.backgroundImage = `url("${img.src}")`;
      loupe.style.backgroundSize = `${imgRect.width * zoom}px ${imgRect.height * zoom}px`;
      loupe.style.backgroundPosition = `${-(x * zoom - 85)}px ${-(y * zoom - 85)}px`;
    });
  });
}

function renderAllLevels(s) {
  $("allRows").innerHTML = s.presets.map(p => {
    const tail = p.status === "done"
      ? `<span class="cz-row-size">${formatBytes(p.size)}</span>
         <span class="cz-row-saving">${saving(p.size, s.file.size)}</span>
         <button class="cz-link" data-save="${p.id}" title="Save…">${icon("download")}</button>`
      : p.status === "failed"
        ? `<span class="cz-row-error" title="${escapeHTML(p.error || "")}">${escapeHTML(p.error || "Failed")}</span><span></span>`
        : `<span class="cz-meta">…</span><span></span><span></span>`;
    return `<div class="cz-row"><span>${escapeHTML(p.name)}</span><span class="cz-spec">${escapeHTML(p.spec)}</span>${tail}</div>`;
  }).join("");
  $("allRows").querySelectorAll("[data-save]").forEach(btn => btn.addEventListener("click", () => save(btn.dataset.save)));
}

// ---------- Images ----------

function renderImages(s) {
  ui.image = Math.min(Math.max(0, ui.image), s.files.length - 1);
  $("emptyState").hidden = true;
  $("results").hidden = false;
  $("fileChip").hidden = false;
  $("pager").hidden = true;
  $("allLevels").hidden = true;
  document.querySelectorAll("#formatToggle [data-format]").forEach(b => b.classList.toggle("active", b.dataset.format === s.format));

  const file = s.files[ui.image];
  $("fileChip").innerHTML = s.files.length === 1
    ? `<span class="cz-file-name">${escapeHTML(file.name)}</span>
       <span class="cz-meta">${formatBytes(file.size)} · ${file.width}×${file.height}</span>`
    : `<span class="cz-file-name">${s.files.length} images</span><span class="cz-meta">${formatBytes(s.totalSize)}</span>`;

  const alpha = s.files.filter(f => f.alpha).length;
  const heic = s.files.some(f => /\.(heic|heif)$/i.test(f.name));
  const notice = $("notice");
  notice.innerHTML = s.format === "jpeg" && heic && !alpha
    ? `<strong>HEIC is already very efficient.</strong> As JPEG the high-quality level can come out larger than the original; AVIF keeps it small.`
    : s.format === "jpeg" && alpha
    ? `<strong>${alpha === s.files.length ? "These images have" : `${alpha} of these images have`} transparency.</strong> JPEG fills it with white; choose AVIF to keep it.`
    : s.format === "avif"
      ? `AVIF is about a third lighter than JPEG and every current browser shows it. Instagram, LinkedIn, WhatsApp and most email apps don't accept it yet: use JPEG there.`
      : "";
  notice.hidden = !notice.innerHTML;

  const thumbs = $("thumbs");
  thumbs.hidden = s.files.length < 2;
  if (s.files.length > 1) {
    thumbs.innerHTML = s.files.map((f, i) => `<button class="cz-thumb ${i === ui.image ? "active" : ""}" data-i="${i}" title="${escapeHTML(f.name)}">
      <img src="/api/img/preview/original?i=${i}&v=${encodeURIComponent(f.name + f.size)}" alt=""></button>`).join("");
    thumbs.querySelectorAll("[data-i]").forEach(b => b.addEventListener("click", () => { ui.image = +b.dataset.i; render(); }));
  }

  const many = s.files.length > 1;
  const version = encodeURIComponent(`${s.files.map(f => f.name + f.size).join("|")}`);
  const photo = (id) => `<div class="cz-preview loading"><img src="/api/img/preview/${id}?i=${ui.image}&format=${s.format}&v=${version}" alt="" onload="this.parentElement.classList.remove('loading')"><div class="cz-loupe"></div></div>`;

  $("cards").innerHTML = `
    <div class="cz-card cz-card--original">
      ${photo("original")}
      <div class="cz-body">
        <span class="cz-meta">ORIGINAL${many ? ` · ${ui.image + 1}/${s.files.length}` : ""}</span>
        <div class="cz-size-row"><span class="cz-size">${formatBytes(many ? s.totalSize : file.size)}</span></div>
        <div class="cz-spec">${file.width}×${file.height}${many ? " · total of all images" : ""}. Hover to compare up close.</div>
      </div>
    </div>` + s.cards.map(card => {
      if (card.status !== "done") {
        return `<div class="cz-card"><div class="cz-preview loading"></div><div class="cz-body">
          <span class="cz-meta">${card.status === "failed" ? escapeHTML(card.error || "FAILED") : `${INTENTS[card.intent]} · ENCODING…`}</span></div></div>`;
      }
      return `<div class="cz-card ${card.intent === "web" ? "cz-card--pick" : ""}">
        ${photo(card.presetID)}
        <div class="cz-body">
          <div class="cz-intent">
            <span class="cz-meta">${INTENTS[card.intent] || ""}</span>
            ${card.intent === "web" ? `<span class="cz-badge">RECOMMENDED</span>` : ""}
          </div>
          <div class="cz-size-row">
            <span class="cz-size">${formatBytes(card.size)}</span>
            <span class="cz-saving">${card.size >= s.totalSize ? "larger than the original" : saving(card.size, s.totalSize)}</span>
          </div>
          <div class="cz-spec">${escapeHTML(card.spec)}${many ? ` · this one ${formatBytes(card.sizes[ui.image])}` : ""}</div>
          <button class="cz-save" data-save="${card.presetID}">${icon("download")} ${many ? `Save ${s.files.length}…` : "Save…"}</button>
        </div>
      </div>`;
    }).join("");
  $("cards").querySelectorAll("[data-save]").forEach(btn => btn.addEventListener("click", () => save(btn.dataset.save)));
  wireLoupes();
}

document.querySelectorAll("#formatToggle [data-format]").forEach(btn => btn.addEventListener("click", () => {
  ui.format = btn.dataset.format;
  localStorage.setItem("matter.compress.format", ui.format);
  refresh();
}));

// ---------- Actions ----------

async function save(id) {
  const url = ui.mode === "images" ? `/api/img/save/${id}?format=${ui.format}` : `/api/pdf/save/${id}`;
  const result = await fetch(url, { method: "POST" }).then(r => r.json()).catch(() => ({}));
  if (result.saved) showToast("Saved");
}

async function choose() {
  const result = await fetch("/api/compress/choose", { method: "POST" }).then(r => r.json()).catch(() => ({}));
  if (result.error) showToast(result.error);
  ui.page = 1;
  ui.image = 0;
  refresh();
}

$("openBtn").addEventListener("click", choose);
$("chooseBtn").addEventListener("click", choose);
$("prevPage").addEventListener("click", () => { ui.page -= 1; refresh(); });
$("nextPage").addEventListener("click", () => { ui.page += 1; refresh(); });
$("grayToggle").addEventListener("click", () => {
  ui.gray = !ui.gray;
  localStorage.setItem("matter.compress.gray", ui.gray ? "1" : "0");
  refresh();
});

$("targetInput").value = ui.target;
$("targetInput").addEventListener("input", (e) => {
  ui.target = e.target.value.trim().replace(",", ".");
  localStorage.setItem("matter.compress.target", ui.target);
  refresh();
});

document.addEventListener("keydown", (e) => {
  if (e.target.tagName === "INPUT") return;
  const step = e.key === "ArrowLeft" ? -1 : e.key === "ArrowRight" ? 1 : 0;
  if (!step) return;
  if (ui.mode === "images") { ui.image += step; render(); } else { ui.page += step; refresh(); }
});

// ---------- Drop a PDF or images anywhere ----------

let dragDepth = 0;
window.addEventListener("dragenter", (e) => { e.preventDefault(); dragDepth += 1; $("dropOverlay").hidden = false; });
window.addEventListener("dragover", (e) => e.preventDefault());
window.addEventListener("dragleave", () => { dragDepth = Math.max(0, dragDepth - 1); if (!dragDepth) $("dropOverlay").hidden = true; });
window.addEventListener("drop", async (e) => {
  e.preventDefault();
  dragDepth = 0; $("dropOverlay").hidden = true;
  const files = [...(e.dataTransfer?.files || [])];
  const pdf = files.find(f => /\.(pdf|docx?)$/i.test(f.name));
  const images = files.filter(f => f.type.startsWith("image/") || /\.(heic|heif|avif|webp)$/i.test(f.name));
  const upload = (file, first) => fetch(`/api/compress/upload?name=${encodeURIComponent(file.name)}&first=${first ? 1 : 0}`, { method: "POST", body: file })
    .then(r => r.json()).catch(() => ({}));
  if (!pdf && !images.length) { showToast("Drop a PDF, a Word document or images"); return; }
  let error = null;
  if (pdf) {
    error = (await upload(pdf, true)).error;
  } else {
    for (const [i, image] of images.entries()) {
      const result = await upload(image, i === 0);
      if (result.error) error = result.error;
    }
  }
  if (error) showToast(error);
  ui.page = 1;
  ui.image = 0;
  refresh();
});

refresh().then(schedule);
