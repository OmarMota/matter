// Matter — PDF compressor page. Polls /api/pdf/state and renders the
// advisor's cards (see PDFCompressionAdvisor.swift for why only a few).

const ui = {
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
  const query = new URLSearchParams({ target: ui.target, gray: ui.gray ? "1" : "0" });
  try {
    ui.state = await fetch(`/api/pdf/state?${query}`).then(r => r.json());
  } catch { return; }
  const s = ui.state;
  const signature = JSON.stringify([s, ui.page]);
  if (signature !== ui.signature) {
    ui.signature = signature;
    render();
  }
}

function schedule() {
  const busy = !ui.state || !ui.state.file || ui.state.running;
  setTimeout(async () => { await refresh(); schedule(); }, busy ? 500 : 1500);
}

// ---------- Rendering ----------

function render() {
  const s = ui.state;
  const hasFile = !!s.file;
  $("emptyState").hidden = hasFile;
  $("results").hidden = !hasFile;
  $("fileChip").hidden = !hasFile;
  $("pager").hidden = !hasFile || s.file.pages < 2;
  $("grayToggle").classList.toggle("active", ui.gray);
  if (!hasFile) return;

  ui.page = Math.min(Math.max(1, ui.page), s.file.pages);
  $("fileChip").innerHTML = `<span class="cz-file-name">${escapeHTML(s.file.name)}</span>
    <span class="cz-meta">${formatBytes(s.file.size)} · ${s.file.pages} ${s.file.pages === 1 ? "PAGE" : "PAGES"}</span>`;
  $("pageLabel").textContent = `${ui.page} / ${s.file.pages}`;

  renderNotice(s);
  renderCards(s);
  renderAllLevels(s);
}

function renderNotice(s) {
  const notice = $("notice");
  let html = "";
  if (s.missingTools.length) {
    html = `Missing <strong>${s.missingTools.join(" and ")}</strong>. Install with <span class="cz-meta">brew install ghostscript qpdf</span>, then reopen the PDF.`;
  } else if (s.nothingToGain) {
    html = "<strong>This PDF is already compact.</strong> No level makes it meaningfully smaller, so there's nothing worth trading quality for.";
  } else if (s.targetUnreachable) {
    const smallest = Math.min(...s.presets.filter(p => p.size).map(p => p.size));
    html = `<strong>No level reaches ${escapeHTML(ui.target)} MB.</strong> The smallest is ${formatBytes(smallest)}${ui.gray ? "" : " — try allowing black &amp; white"}.`;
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

  const pick = s.cards.find(c => c.fitsTarget)?.presetID
    ?? s.cards.find(c => c.intent === "screen")?.presetID
    ?? s.cards[0]?.presetID;

  host.innerHTML = originalCard(s) + s.cards.map(card => `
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

function originalCard(s) {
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

// ---------- Actions ----------

async function save(id) {
  const result = await fetch(`/api/pdf/save/${id}`, { method: "POST" }).then(r => r.json()).catch(() => ({}));
  if (result.saved) showToast("Saved");
}

async function choose() {
  const result = await fetch("/api/pdf/choose", { method: "POST" }).then(r => r.json()).catch(() => ({}));
  if (result.error) showToast(result.error);
  ui.page = 1;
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
  if (e.key === "ArrowLeft") { ui.page -= 1; refresh(); }
  if (e.key === "ArrowRight") { ui.page += 1; refresh(); }
});

// ---------- Drop a PDF anywhere ----------

let dragDepth = 0;
window.addEventListener("dragenter", (e) => { e.preventDefault(); dragDepth += 1; $("dropOverlay").hidden = false; });
window.addEventListener("dragover", (e) => e.preventDefault());
window.addEventListener("dragleave", () => { dragDepth = Math.max(0, dragDepth - 1); if (!dragDepth) $("dropOverlay").hidden = true; });
window.addEventListener("drop", async (e) => {
  e.preventDefault();
  dragDepth = 0; $("dropOverlay").hidden = true;
  const file = [...(e.dataTransfer?.files || [])].find(f => f.name.toLowerCase().endsWith(".pdf"));
  if (!file) { showToast("Drop a PDF"); return; }
  const result = await fetch(`/api/pdf/upload?name=${encodeURIComponent(file.name)}`, { method: "POST", body: file })
    .then(r => r.json()).catch(() => ({}));
  if (result.error) showToast(result.error);
  ui.page = 1;
  refresh();
});

refresh().then(schedule);
