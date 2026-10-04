// Matter — the Wall. Talks only to its own local server (same origin), so
// every fetch() below is a plain relative path.

const state = {
  items: [],
  collections: [],
  membership: {},       // collectionID -> [assetID]
  scope: { kind: "all" }, // {kind:"all"|"favorites"|"unorganized"} or {kind:"collection", id}
  kindFilter: "",
  sourceFilter: "",
  sort: "newest",
  dateFilter: "any",
  showArchived: false,
  query: "",
  cardWidth: 200,
  theme: localStorage.getItem("matter.theme") || "dark",
  selectedID: null,
  detail: null,
  renamingCollectionID: null,
  suggestions: [],
};

// ---------- API ----------

const api = {
  get(path) { return fetch(path).then(r => r.json()); },
  post(path, body) {
    return fetch(path, {
      method: "POST",
      headers: body !== undefined ? { "Content-Type": "application/json" } : {},
      body: body !== undefined ? JSON.stringify(body) : undefined,
    }).then(r => r.json());
  },
  del(path) { return fetch(path, { method: "DELETE" }).then(r => r.json()); },
};

// ---------- Bootstrap ----------

document.documentElement.setAttribute("data-theme", state.theme);

// Every static [data-icon] placeholder gets its Lucide markup once, up front.
document.querySelectorAll("[data-icon]").forEach(el => { el.innerHTML = icon(el.dataset.icon); });

async function loadAll() {
  const [items, collections, membership] = await Promise.all([
    api.get("/api/items"), api.get("/api/collections"), api.get("/api/membership"),
  ]);
  state.items = items;
  state.collections = collections;
  state.membership = membership;
  if (state.scope.kind === "collections") {
    state.suggestions = await api.get("/api/collections/suggested").catch(() => []);
  }
  renderSidebar();
  renderGrid();
  renderSourceOptions();
  if (state.selectedID) refreshDetail();
}

async function loadAIStatus() {
  const pill = document.getElementById("aiPill");
  try {
    const status = await api.get("/api/ai-status");
    pill.dataset.state = status.state;
    pill.textContent = {
      disabled: "AI off", notInstalled: "Model missing", installed: "AI ready", unavailable: "AI unavailable",
    }[status.state] || status.state;
    pill.title = status.detail || "";
  } catch { /* server not up yet on first tick */ }
}

async function loadAutoImport() {
  try {
    const { enabled } = await api.get("/api/preferences/auto-import");
    document.getElementById("autoImportCheck").checked = enabled;
    const naming = await api.get("/api/preferences/auto-name");
    document.getElementById("autoNameCheck").checked = naming.enabled;
  } catch {}
}

loadAll();
loadAIStatus();
loadAutoImport();
setInterval(loadAll, 4000);
setInterval(loadAIStatus, 8000);

// ---------- Filtering / sorting ----------

function visibleItems() {
  const inScope = (item) => {
    switch (state.scope.kind) {
      case "all": return true;
      case "favorites": return item.isFavorite;
      case "unorganized":
        return !item.hasTags && !Object.values(state.membership).some(ids => ids.includes(item.id));
      case "collection":
        return (state.membership[state.scope.id] || []).includes(item.id);
      default: return true;
    }
  };
  const q = state.query.trim().toLowerCase();
  const now = new Date();
  const matchesDate = (importedAt) => {
    if (state.dateFilter === "any") return true;
    const d = new Date(importedAt);
    if (state.dateFilter === "today") return d.toDateString() === now.toDateString();
    if (state.dateFilter === "thisWeek") {
      const days = (now - d) / 86400000;
      return days >= 0 && days < 7;
    }
    if (state.dateFilter === "thisMonth") return d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth();
    if (state.dateFilter === "thisYear") return d.getFullYear() === now.getFullYear();
    return true;
  };

  // "Images" covers GIFs too; documents are PDFs, Word, Pages, slides, sheets, text.
  const matchesKind = (kind) => !state.kindFilter
    || kind === state.kindFilter
    || (state.kindFilter === "image" && kind === "gif");

  let list = state.items.filter(item =>
    inScope(item)
    && (state.showArchived || !item.isArchived)
    && matchesKind(item.kind)
    && (!state.sourceFilter || item.sourceDomain === state.sourceFilter)
    && matchesDate(item.importedAt)
    && (!q || item.searchText.includes(q) || item.title.toLowerCase().includes(q))
  );

  switch (state.sort) {
    case "oldest": list = [...list].reverse(); break;
    case "largest": list = [...list].sort((a, b) => b.byteSize - a.byteSize); break;
    case "titleAZ": list = [...list].sort((a, b) => a.title.localeCompare(b.title)); break;
    default: break; // "newest" — /api/items already comes back newest-first
  }
  return list;
}

// ---------- Sidebar ----------

function renderSidebar() {
  for (const row of document.querySelectorAll('#sidebar .rail-item[data-scope]')) {
    row.classList.toggle("active", state.scope.kind === row.dataset.scope);
  }
  const list = document.getElementById("collectionsRail");
  list.innerHTML = "";
  for (const coll of state.collections) {
    const row = document.createElement("button");
    row.className = "rail-item" + (state.scope.kind === "collection" && state.scope.id === coll.id ? " active" : "");
    row.title = coll.name;
    if (state.renamingCollectionID === coll.id) {
      row.innerHTML = `<span class="rail-icon"></span><input class="rename-field" value="${escapeAttr(coll.name)}">`;
      const input = row.querySelector("input");
      input.addEventListener("keydown", (e) => {
        if (e.key === "Enter") commitRename(coll.id, input.value);
        if (e.key === "Escape") { state.renamingCollectionID = null; renderSidebar(); }
      });
      input.addEventListener("blur", () => commitRename(coll.id, input.value));
      queueMicrotask(() => { input.focus(); input.select(); });
    } else {
      const initial = coll.name.trim().charAt(0).toUpperCase() || "?";
      row.innerHTML = `<span class="rail-icon rail-icon--letter">${escapeHTML(initial)}</span><span class="rail-label"><span class="collection-name">${escapeHTML(coll.name)}</span><span class="rail-count">${coll.count}</span></span>`;
      row.addEventListener("click", () => { state.scope = { kind: "collection", id: coll.id }; renderSidebar(); renderGrid(); });
      row.addEventListener("contextmenu", (e) => {
        e.preventDefault();
        showContextMenu(e.clientX, e.clientY, [
          { label: "Rename", action: () => { state.renamingCollectionID = coll.id; renderSidebar(); } },
          { label: "Delete Collection", danger: true, action: async () => {
              await api.del(`/api/collections/${coll.id}`);
              if (state.scope.kind === "collection" && state.scope.id === coll.id) state.scope = { kind: "all" };
              loadAll();
            } },
        ]);
      });
    }
    list.appendChild(row);
  }
}

async function commitRename(id, name) {
  state.renamingCollectionID = null;
  name = name.trim();
  if (name) await api.post(`/api/collections/${id}/rename`, { name });
  loadAll();
}

document.querySelectorAll('#sidebar .rail-item[data-scope]').forEach(row => {
  row.addEventListener("click", () => {
    state.scope = { kind: row.dataset.scope };
    renderSidebar();
    if (state.scope.kind === "collections") loadAll(); else renderGrid();
  });
});

// "#collections" opens straight onto the folders (deep links, screenshots).
if (location.hash === "#collections") state.scope = { kind: "collections" };

// ---------- Collections (folders, Shelf-style) ----------

function openCollection(id) {
  state.scope = { kind: "collection", id };
  renderSidebar(); renderGrid();
  document.getElementById("content").scrollTop = 0;
}

function renderScopeHeader() {
  const header = document.getElementById("scopeHeader");
  if (state.scope.kind === "collections") {
    const suggested = (state.suggestions || []).length;
    header.innerHTML = `<div><div class="eyebrow">LIBRARY</div><div class="scope-title">Collections</div></div>
      <span class="scope-meta">${state.collections.length} yours${suggested ? ` · ${suggested} suggested` : ""}</span>`;
    header.hidden = false;
  } else if (state.scope.kind === "collection") {
    const coll = state.collections.find(c => c.id === state.scope.id);
    header.innerHTML = `<button class="back-pill" id="backToCollections">${icon("chevron-left")} Collections</button>
      <div class="scope-title">${escapeHTML(coll?.name || "")}</div>
      <span class="scope-meta">${(state.membership[state.scope.id] || []).length} items</span>`;
    header.hidden = false;
    header.querySelector("#backToCollections").addEventListener("click", () => {
      state.scope = { kind: "collections" }; renderSidebar(); loadAll();
    });
  } else {
    header.hidden = true;
  }
}

function fanHTML(assetIDs) {
  const byID = new Map(state.items.map(i => [i.id, i]));
  const shown = assetIDs.map(id => byID.get(id)).filter(i => i && i.hasThumbnail).slice(0, 3);
  if (!shown.length) return `<div class="fan fan--empty">${icon("folder-open")}</div>`;
  return `<div class="fan fan--${shown.length}">${shown.map((item, i) =>
    `<img class="fan-card fan-card--${i}" src="/media/thumbnail/${item.id}" alt="">`).join("")}</div>`;
}

let collectionsSignature = "";
function renderCollections() {
  const host = document.getElementById("collectionsView");
  // loadAll polls every few seconds; only rebuild when something changed, so
  // thumbnails don't flicker and a pressed button isn't swapped out.
  const signature = JSON.stringify([state.collections, state.membership, state.suggestions]);
  if (signature === collectionsSignature && host.childElementCount) return;
  collectionsSignature = signature;
  const yours = state.collections.map(coll => {
    const ids = state.membership[coll.id] || [];
    return `<button class="folder" data-open="${coll.id}">
      <div class="folder-stage">${fanHTML(ids)}</div>
      <div class="folder-body"><div class="eyebrow">${ids.length} ${ids.length === 1 ? "ITEM" : "ITEMS"}</div>
      <div class="folder-name">${escapeHTML(coll.name)}</div></div></button>`;
  }).join("");
  const create = `<button class="folder folder--new" id="newFolderCard">
      <div class="folder-stage"><div class="fan fan--empty">${icon("plus")}</div></div>
      <div class="folder-body"><div class="eyebrow">YOURS</div><div class="folder-name">New collection</div></div></button>`;
  const suggestions = (state.suggestions || []).map(s => `
    <div class="folder folder--suggested" data-key="${escapeAttr(s.key)}">
      <div class="folder-stage">${fanHTML(s.assetIDs)}</div>
      <div class="folder-body">
        <div class="eyebrow">SUGGESTED · ${s.count} ITEMS</div>
        <div class="folder-name">${escapeHTML(s.name)}</div>
        <div class="folder-actions">
          <button class="pill pill--invert" data-accept="${escapeAttr(s.key)}">${icon("plus")} Add</button>
          <button class="pill" data-dismiss="${escapeAttr(s.key)}">Dismiss</button>
        </div>
      </div>
    </div>`).join("");

  host.innerHTML = `
    <section class="folder-section">
      <div class="section-head"><div class="eyebrow">YOURS</div></div>
      <div class="folder-grid">${yours}${create}</div>
    </section>
    ${suggestions ? `<section class="folder-section">
      <div class="section-head"><div class="eyebrow">SUGGESTED FROM TAGS</div>
      <div class="section-note">Grouped by what the on-device model saw. Add one to keep it, or dismiss it.</div></div>
      <div class="folder-grid">${suggestions}</div></section>` : ""}`;

  host.querySelectorAll("[data-open]").forEach(el => el.addEventListener("click", () => openCollection(el.dataset.open)));
  host.querySelector("#newFolderCard").addEventListener("click", () => document.getElementById("newCollectionBtn").click());
  host.querySelectorAll("[data-accept]").forEach(el => el.addEventListener("click", async (e) => {
    e.stopPropagation();
    const s = state.suggestions.find(x => x.key === el.dataset.accept);
    const name = await showPrompt("Add collection", `${s.count} items tagged “${s.name}”.`, s.name);
    if (name === null) return;
    await api.post("/api/collections/suggested/accept", { key: s.key, name: name.trim() });
    showToast(`Added “${name.trim() || s.name}”`);
    loadAll();
  }));
  host.querySelectorAll("[data-dismiss]").forEach(el => el.addEventListener("click", async (e) => {
    e.stopPropagation();
    await api.post("/api/collections/suggested/dismiss", { key: el.dataset.dismiss });
    loadAll();
  }));
}

const railEl = document.getElementById("sidebar");
if (localStorage.getItem("matter.railExpanded") === "1") railEl.classList.add("expanded");
document.getElementById("railToggle").addEventListener("click", () => {
  railEl.classList.toggle("expanded");
  localStorage.setItem("matter.railExpanded", railEl.classList.contains("expanded") ? "1" : "0");
});

document.getElementById("newCollectionBtn").addEventListener("click", async () => {
  const name = await showPrompt("New Collection", "Name this collection", "New Collection");
  if (name === null) return;
  const coll = await api.post("/api/collections", { name: name.trim() || "New Collection" });
  await loadAll();
  state.renamingCollectionID = coll.id;
  renderSidebar();
});

// ---------- Context menu ----------

function showContextMenu(x, y, items) {
  document.querySelectorAll(".context-menu").forEach(m => m.remove());
  const menu = document.createElement("div");
  menu.className = "context-menu";
  menu.style.left = x + "px";
  menu.style.top = y + "px";
  for (const item of items) {
    const btn = document.createElement("button");
    btn.textContent = item.label;
    if (item.danger) btn.classList.add("danger");
    btn.addEventListener("click", () => { menu.remove(); item.action(); });
    menu.appendChild(btn);
  }
  document.body.appendChild(menu);
  const dismiss = (e) => { if (!menu.contains(e.target)) { menu.remove(); document.removeEventListener("mousedown", dismiss); } };
  document.addEventListener("mousedown", dismiss);
}

// ---------- Grid ----------

function renderSourceOptions() {
  const domains = [...new Set(state.items.map(i => i.sourceDomain).filter(Boolean))].sort();
  const select = document.getElementById("sourceFilter");
  const current = select.value;
  select.innerHTML = '<option value="">Any source</option>' + domains.map(d => `<option value="${escapeAttr(d)}">${escapeHTML(d)}</option>`).join("");
  select.value = domains.includes(current) ? current : "";
}

function linkProvider(domain) {
  if (!domain) return "generic";
  const d = domain.toLowerCase();
  if (d.includes("youtube.com") || d.includes("youtu.be")) return "youtube";
  if (d.includes("x.com") || d.includes("twitter.com")) return "x";
  return "generic";
}

function renderGrid() {
  const grid = document.getElementById("grid");
  const empty = document.getElementById("emptyState");
  const collectionsView = document.getElementById("collectionsView");
  renderScopeHeader();
  if (state.scope.kind === "collections") {
    grid.hidden = true; empty.hidden = true; collectionsView.hidden = false;
    renderCollections();
    return;
  }
  collectionsView.hidden = true;
  const visible = visibleItems();

  if (state.items.length === 0) {
    grid.hidden = true; empty.hidden = false;
    document.getElementById("emptyTitle").textContent = "Your Base is empty";
    document.getElementById("emptySubtitle").textContent = "Drag images or videos here, or use Import.";
    return;
  }
  if (visible.length === 0) {
    grid.hidden = true; empty.hidden = false;
    document.getElementById("emptyTitle").textContent = "Nothing matches";
    document.getElementById("emptySubtitle").textContent = "Adjust the filter, search, or collection.";
    return;
  }
  grid.hidden = false; empty.hidden = true;
  grid.innerHTML = "";
  const gap = 2;
  const count = Math.max(1, Math.floor((grid.clientWidth + gap) / (state.cardWidth + gap)));
  const columns = Array.from({ length: count }, () => document.createElement("div"));
  columns.forEach(col => { col.className = "masonry-col"; grid.appendChild(col); });
  visible.forEach((item, i) => columns[i % count].appendChild(buildCard(item)));
}

// Column count depends on the grid's actual width, so a window resize (or
// the rail expanding/collapsing) needs a re-layout, not just a style tweak.
new ResizeObserver(() => renderGrid()).observe(document.getElementById("content"));

function buildCard(item) {
  const card = document.createElement("div");
  card.className = "card" + (item.isArchived ? " archived" : "");

  const media = document.createElement("div");
  media.className = "card-media";
  const isLinkPreview = item.isLinkPreview;

  if (item.hasThumbnail) {
    const img = document.createElement("img");
    img.src = `/media/thumbnail/${item.id}`;
    img.loading = "lazy";
    media.appendChild(img);
  } else {
    const glyph = item.kind === "video" ? "film" : item.kind === "document" ? "file-text" : "image";
    media.innerHTML = `<div class="placeholder-icon">${icon(glyph)}<span class="placeholder-format">${escapeHTML(item.format)}</span></div>`;
  }

  if (item.isFavorite) {
    const star = document.createElement("span");
    star.className = "badge-favorite"; star.innerHTML = icon("star", "icon-filled");
    media.appendChild(star);
  }

  if (item.kind === "video") {
    const badge = document.createElement("span");
    badge.className = "badge-play"; badge.innerHTML = icon("play", "icon-filled");
    media.appendChild(badge);

    let video = null;
    media.addEventListener("mouseenter", () => {
      badge.classList.add("hidden");
      video = document.createElement("video");
      video.src = `/media/original/${item.id}`;
      video.muted = true; video.loop = true; video.autoplay = true; video.playsInline = true;
      video.style.position = "absolute"; video.style.inset = "0"; video.style.width = "100%"; video.style.height = "100%";
      media.appendChild(video);
    });
    media.addEventListener("mouseleave", () => {
      badge.classList.remove("hidden");
      if (video) { video.pause(); video.remove(); video = null; }
    });
  } else if (isLinkPreview) {
    const provider = linkProvider(item.sourceDomain);
    const badge = document.createElement("span");
    badge.className = "badge-link " + provider;
    badge.innerHTML = provider === "youtube" ? icon("play", "icon-filled") : provider === "x" ? "X" : icon("link");
    media.appendChild(badge);

    const info = document.createElement("button");
    info.className = "badge-info"; info.innerHTML = icon("info");
    info.title = "Notes, tags, and details";
    info.addEventListener("click", (e) => { e.stopPropagation(); openDetail(item.id); });
    media.appendChild(info);
  }

  // Title/domain live as a hover-revealed overlay on the image itself —
  // the grid stays pure images at rest.
  const caption = document.createElement("div");
  caption.className = "card-caption";
  caption.innerHTML = `<div class="card-title">${escapeHTML(item.title)}</div>` +
    (item.sourceDomain ? `<div class="card-domain">${escapeHTML(item.sourceDomain)}</div>` : "") +
    `<div class="card-meta">${escapeHTML(item.format || "FILE")} · ${formatBytes(item.byteSize)}</div>`;
  media.appendChild(caption);

  card.appendChild(media);

  card.addEventListener("click", () => {
    if (isLinkPreview && item.sourceURL) {
      api.post("/api/open-external", { url: item.sourceURL });
    } else {
      openDetail(item.id);
    }
  });
  card.addEventListener("contextmenu", (e) => {
    e.preventDefault();
    showCardContextMenu(e.clientX, e.clientY, item);
  });

  return card;
}

function showCardContextMenu(x, y, item) {
  const items = [
    { label: item.isFavorite ? "Remove Favorite" : "Favorite", action: () => api.post(`/api/favorite/${item.id}`, { value: !item.isFavorite }).then(loadAll) },
  ];
  if (state.collections.length) {
    for (const coll of state.collections) {
      const inIt = (state.membership[coll.id] || []).includes(item.id);
      items.push({ label: `${inIt ? "✓ " : ""}${coll.name}`, action: () => api.post(`/api/collections/${coll.id}/members/${item.id}`, { value: !inIt }).then(loadAll) });
    }
  }
  items.push({ label: item.isArchived ? "Unarchive" : "Archive", action: () => api.post(`/api/archive/${item.id}`, { value: !item.isArchived }).then(loadAll) });
  items.push({ label: "Edit a Copy", action: () => api.post(`/api/edit/${item.id}`) });
  items.push({ label: "Reveal in Finder", action: () => api.post(`/api/reveal/${item.id}`) });
  items.push({ label: "Delete from Base", danger: true, action: () => api.del(`/api/assets/${item.id}`).then(loadAll) });
  showContextMenu(x, y, items);
}

// ---------- Toolbar wiring ----------

document.getElementById("importBtn").addEventListener("click", () => runImport(() => api.post("/api/import/files")));
document.getElementById("pasteBtn").addEventListener("click", () => runImport(() => api.post("/api/import/paste")));
document.getElementById("urlBtn").addEventListener("click", async () => {
  const url = await showPrompt("Save from a URL", "Paste a link to an image, a video, or a page — Matter downloads it into the Base.", "https://");
  if (!url) return;
  runImport(async () => {
    const result = await api.post("/api/import/url", { url: url.trim() });
    if (result.error) showToast("Couldn't save that link: " + result.error);
  });
});

async function runImport(work) {
  const spinner = document.getElementById("importSpinner");
  spinner.hidden = false;
  try { await work(); } finally { spinner.hidden = true; await loadAll(); }
}

document.addEventListener("keydown", (e) => {
  if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "v" && !isTypingTarget(e.target) && document.getElementById("detailOverlay").hidden) {
    runImport(() => api.post("/api/import/paste"));
  }
});
function isTypingTarget(el) { return el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA"); }

document.querySelectorAll("#kindFilter button").forEach(btn => {
  btn.addEventListener("click", () => {
    document.querySelectorAll("#kindFilter button").forEach(b => b.classList.remove("active"));
    btn.classList.add("active");
    state.kindFilter = btn.dataset.kind;
    renderGrid();
  });
});
document.getElementById("sourceFilter").addEventListener("change", (e) => { state.sourceFilter = e.target.value; renderGrid(); });
document.getElementById("sortSelect").addEventListener("change", (e) => { state.sort = e.target.value; renderGrid(); });
document.getElementById("dateSelect").addEventListener("change", (e) => { state.dateFilter = e.target.value; renderGrid(); });
document.getElementById("archivedToggle").addEventListener("change", (e) => {
  state.showArchived = e.target.checked;
  renderGrid();
});
document.getElementById("cardSize").addEventListener("input", (e) => {
  state.cardWidth = Number(e.target.value);
  renderGrid();
});
document.getElementById("searchInput").addEventListener("input", (e) => { state.query = e.target.value; renderGrid(); });

document.getElementById("themeToggle").addEventListener("click", () => {
  state.theme = state.theme === "dark" ? "light" : state.theme === "light" ? "system" : "dark";
  localStorage.setItem("matter.theme", state.theme);
  document.documentElement.setAttribute("data-theme", state.theme === "system" ? (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light") : state.theme);
});

// #toolbar clips overflow (needed for its own horizontal-scroll fallback),
// which was silently clipping these dropdowns too since they were
// positioned relative to an ancestor inside it. Moving each to <body> and
// placing it with `fixed` from the trigger's actual screen position sidesteps
// that ancestor entirely — the same trick showCardContextMenu already uses.
function wireDropdown(btn, menu) {
  function place() {
    document.body.appendChild(menu);
    menu.hidden = false;
    const rect = btn.getBoundingClientRect();
    const width = menu.offsetWidth;
    menu.style.top = (rect.bottom + 6) + "px";
    menu.style.left = Math.max(8, Math.min(rect.right - width, window.innerWidth - width - 8)) + "px";
  }
  btn.addEventListener("click", (e) => {
    e.stopPropagation();
    if (!menu.hidden) { menu.hidden = true; return; }
    place();
  });
  document.addEventListener("click", (e) => { if (!menu.hidden && !menu.contains(e.target) && e.target !== btn) menu.hidden = true; });
  window.addEventListener("resize", () => { if (!menu.hidden) place(); });
}

wireDropdown(document.getElementById("moreBtn"), document.getElementById("moreMenu"));
wireDropdown(document.getElementById("filtersBtn"), document.getElementById("filtersPopover"));
document.getElementById("autoImportCheck").addEventListener("change", (e) => {
  api.post("/api/preferences/auto-import", { enabled: e.target.checked });
});
document.getElementById("autoNameCheck").addEventListener("change", (e) => {
  api.post("/api/preferences/auto-name", { enabled: e.target.checked });
});

// ---------- Drag & drop upload ----------

const dropOverlay = document.getElementById("dropOverlay");
let dragDepth = 0;
window.addEventListener("dragenter", (e) => { e.preventDefault(); dragDepth++; dropOverlay.hidden = false; });
window.addEventListener("dragover", (e) => e.preventDefault());
window.addEventListener("dragleave", () => { dragDepth = Math.max(0, dragDepth - 1); if (dragDepth === 0) dropOverlay.hidden = true; });
window.addEventListener("drop", async (e) => {
  e.preventDefault();
  dragDepth = 0; dropOverlay.hidden = true;
  const files = [...(e.dataTransfer?.files || [])];
  if (!files.length) return;
  runImport(async () => {
    for (const file of files) {
      await fetch(`/api/import/upload?name=${encodeURIComponent(file.name)}`, { method: "POST", body: file });
    }
  });
});

// ---------- Detail overlay ----------

const overlay = document.getElementById("detailOverlay");

async function openDetail(id) {
  state.selectedID = id;
  overlay.hidden = false;
  await refreshDetail();
}

async function refreshDetail() {
  if (!state.selectedID) return;
  const detail = await api.get(`/api/detail/${state.selectedID}`);
  state.detail = detail;
  renderDetail();
}

function closeDetail() {
  overlay.hidden = true;
  state.selectedID = null;
  state.detail = null;
}
document.getElementById("detailClose").addEventListener("click", closeDetail);
document.addEventListener("keydown", (e) => {
  if (overlay.hidden) return;
  if (e.key === "Escape") closeDetail();
  if (e.key === "ArrowLeft") stepDetail(-1);
  if (e.key === "ArrowRight") stepDetail(1);
});

function siblingIDs() { return visibleItems().map(i => i.id); }

function stepDetail(delta) {
  const ids = siblingIDs();
  const i = ids.indexOf(state.selectedID);
  const j = i + delta;
  if (i < 0 || j < 0 || j >= ids.length) return;
  openDetail(ids[j]);
}
document.getElementById("detailPrev").addEventListener("click", () => stepDetail(-1));
document.getElementById("detailNext").addEventListener("click", () => stepDetail(1));

let paletteCount = 4;

function renderDetail() {
  const d = state.detail;
  if (!d) return;
  const ids = siblingIDs();
  const i = ids.indexOf(state.selectedID);
  document.getElementById("detailPrev").disabled = i <= 0;
  document.getElementById("detailNext").disabled = i < 0 || i >= ids.length - 1;

  const media = document.getElementById("detailMedia");
  media.innerHTML = "";
  if (d.kind === "video") {
    const video = document.createElement("video");
    video.src = `/media/original/${d.id}`;
    video.controls = true; video.autoplay = false;
    media.appendChild(video);
  } else if (d.kind === "document") {
    // WebKit renders PDFs inline; other documents show their Quick Look page.
    const isPDF = (d.facts?.format || "").toUpperCase() === "PDF";
    const el = document.createElement(isPDF ? "iframe" : "img");
    el.src = isPDF ? `/media/original/${d.id}` : `/media/thumbnail/${d.id}`;
    el.className = isPDF ? "detail-document" : "";
    media.appendChild(el);
  } else {
    const img = document.createElement("img");
    img.src = `/media/original/${d.id}`;
    media.appendChild(img);
  }

  const panel = document.getElementById("detailPanel");
  const shownColors = d.dominantColors.slice(0, Math.max(Math.min(4, d.dominantColors.length), Math.min(paletteCount, d.dominantColors.length)));

  panel.innerHTML = `
    <div>
      <div class="detail-title">${escapeHTML(d.title)}</div>
      ${d.summary ? `<div class="detail-summary">${escapeHTML(d.summary)}</div>` : ""}
      <div class="detail-date">${new Date(d.facts.importedAt).toLocaleDateString()}</div>
    </div>
    <div id="aiRow"></div>
    ${d.tags.length ? `<div class="tag-list">${d.tags.map(t => `<span class="tag-pill"><span class="tag-hash">#</span>${escapeHTML(t)}</span>`).join("")}</div>` : ""}
    <div class="icon-row">
      <button id="favBtn" class="${d.isFavorite ? "active-favorite" : ""}" title="${d.isFavorite ? "Remove favorite" : "Favorite"}">${icon("heart", d.isFavorite ? "icon-filled" : "")}</button>
      <button id="copyBtn" title="Copy">${icon("copy")}</button>
      <button id="editBtn" title="Edit a copy (trim videos, annotate images)">${icon("square-pen")}</button>
      <button id="openBtn" title="Open Original">${icon("external-link")}</button>
      <button id="revealBtn" title="Reveal in Finder">${icon("folder-open")}</button>
      <span class="spacer"></span>
      <button id="deleteBtn" class="danger" title="Delete">${icon("trash-2")}</button>
    </div>
    <hr class="detail-hr">
    <div>
      <span class="field-label">Title</span>
      <input class="field-input" id="titleField" value="${escapeAttr(d.customTitle || "")}" placeholder="${escapeAttr(d.title)}">
    </div>
    <div>
      <span class="field-label">Notes — why I saved it</span>
      <textarea class="field-textarea" id="notesField">${escapeHTML(d.notes || "")}</textarea>
    </div>
    <div class="tag-editor">
      <span class="field-label">My tags</span>
      <div class="tag-list" id="manualTagList">${d.manualTags.map(t => `<span class="tag-pill"><span class="tag-hash">#</span>${escapeHTML(t)}</span>`).join("")}</div>
      <div class="tag-add-row">
        <input class="field-input" id="tagAddInput" placeholder="Add tag">
        <button id="tagAddBtn">Add</button>
      </div>
    </div>
    <div class="archive-row"><label><input type="checkbox" id="archivedField" ${d.isArchived ? "checked" : ""}> Archived</label></div>
    <button class="save-btn" id="saveBtn">Save</button>
    ${d.dominantColors.length ? `
    <hr class="detail-hr">
    <div>
      <div class="palette-header">
        <span class="field-label">Palette</span>
        <div class="stepper">
          <button id="paletteDown" ${paletteCount <= Math.min(4, d.dominantColors.length) ? "disabled" : ""}>${icon("minus")}</button>
          <span id="paletteCountLabel">${shownColors.length}</span>
          <button id="paletteUp" ${paletteCount >= d.dominantColors.length ? "disabled" : ""}>${icon("plus")}</button>
        </div>
      </div>
      <div class="palette-swatches" id="paletteSwatches">
        ${shownColors.map(hex => `<div class="swatch" data-hex="${hex}" style="background:${hex}" title="Click to copy ${hex}"></div>`).join("")}
        <button class="figma-copy-btn" id="figmaCopyBtn">${icon("copy")} Copy for Figma</button>
      </div>
    </div>` : ""}
    <hr class="detail-hr">
    <div class="facts-grid">
      <span class="fact-label">Kind</span><span class="fact-value">${escapeHTML(d.facts.kind)}</span>
      <span class="fact-label">Format</span><span class="fact-value">${escapeHTML(d.facts.format)}</span>
      ${d.facts.dimensions ? `<span class="fact-label">Dimensions</span><span class="fact-value">${escapeHTML(d.facts.dimensions)}</span>` : ""}
      ${d.facts.duration ? `<span class="fact-label">Duration</span><span class="fact-value">${escapeHTML(d.facts.duration)}</span>` : ""}
      <span class="fact-label">Size</span><span class="fact-value">${escapeHTML(d.facts.size)}</span>
      <span class="fact-label">Source</span><span class="fact-value">${escapeHTML(d.facts.source)}</span>
      ${d.facts.from ? `<span class="fact-label">From</span><span class="fact-value">${escapeHTML(d.facts.from)}</span>` : ""}
    </div>
    ${d.ocrText ? `<details class="ocr-disclosure"><summary>${d.kind === "document" ? "Document text" : "Recognised text"}</summary><pre>${escapeHTML(d.ocrText)}</pre></details>` : ""}
  `;

  renderAIRow();
  wireDetailControls();
}

let analyzing = false;
function renderAIRow() {
  const row = document.getElementById("aiRow");
  if (!row) return;
  const d = state.detail;
  if (analyzing || d.aiStatus === "running") {
    row.innerHTML = `<div class="ai-analyzing">${icon("loader-circle", "icon-spin")}Analyzing…</div>`;
  } else if (d.aiStatus !== "succeeded") {
    row.innerHTML = `<button class="ai-analyze-btn" id="analyzeBtn">${icon("sparkles")} Analyze with AI</button>`;
    document.getElementById("analyzeBtn").addEventListener("click", async () => {
      analyzing = true; renderAIRow();
      await api.post(`/api/analyze/${d.id}`);
      pollAnalysis();
    });
  } else {
    row.innerHTML = "";
  }
}

async function pollAnalysis() {
  for (let i = 0; i < 40; i++) {
    await new Promise(r => setTimeout(r, 750));
    const detail = await api.get(`/api/detail/${state.selectedID}`);
    if (detail.aiStatus !== "running" && !(i === 0)) { state.detail = detail; analyzing = false; renderDetail(); return; }
    if (detail.aiStatus === "succeeded" || detail.aiStatus === "failed") { state.detail = detail; analyzing = false; renderDetail(); return; }
  }
  analyzing = false;
  refreshDetail();
}

function wireDetailControls() {
  const d = state.detail;

  document.getElementById("favBtn").addEventListener("click", async () => {
    await api.post(`/api/favorite/${d.id}`, { value: !d.isFavorite });
    await refreshDetail(); loadAll();
  });
  document.getElementById("copyBtn").addEventListener("click", () => { api.post(`/api/copy/${d.id}`); showToast("Copied"); });
  document.getElementById("editBtn").addEventListener("click", () => api.post(`/api/edit/${d.id}`));
  document.getElementById("openBtn").addEventListener("click", () => api.post(`/api/open-original/${d.id}`));
  document.getElementById("revealBtn").addEventListener("click", () => api.post(`/api/reveal/${d.id}`));
  document.getElementById("deleteBtn").addEventListener("click", async () => {
    const ok = await showConfirm("Delete this asset?", "This removes it from the Base permanently.");
    if (!ok) return;
    await api.del(`/api/assets/${d.id}`);
    closeDetail(); loadAll();
  });

  document.getElementById("tagAddBtn").addEventListener("click", addManualTag);
  document.getElementById("tagAddInput").addEventListener("keydown", (e) => { if (e.key === "Enter") addManualTag(); });

  document.getElementById("saveBtn").addEventListener("click", saveDetailEdits);

  const paletteUp = document.getElementById("paletteUp"), paletteDown = document.getElementById("paletteDown");
  if (paletteUp) paletteUp.addEventListener("click", () => { paletteCount = Math.min(paletteCount + 1, d.dominantColors.length); renderDetail(); });
  if (paletteDown) paletteDown.addEventListener("click", () => { paletteCount = Math.max(paletteCount - 1, Math.min(4, d.dominantColors.length)); renderDetail(); });
  document.querySelectorAll(".swatch").forEach(sw => sw.addEventListener("click", () => {
    navigator.clipboard.writeText(sw.dataset.hex);
    showToast(`Copied ${sw.dataset.hex}`);
  }));
  const figmaBtn = document.getElementById("figmaCopyBtn");
  if (figmaBtn) figmaBtn.addEventListener("click", () => copyPaletteForFigma([...document.querySelectorAll(".swatch")].map(s => s.dataset.hex)));
}

let pendingManualTags = null;
function addManualTag() {
  const input = document.getElementById("tagAddInput");
  const tag = input.value.trim();
  if (!tag) return;
  const list = document.getElementById("manualTagList");
  if ([...list.querySelectorAll(".tag-pill")].some(p => p.textContent.replace("#", "") === tag)) { input.value = ""; return; }
  const pill = document.createElement("span");
  pill.className = "tag-pill";
  pill.innerHTML = `<span class="tag-hash">#</span>${escapeHTML(tag)}`;
  list.appendChild(pill);
  input.value = "";
}

async function saveDetailEdits() {
  const d = state.detail;
  const manualTags = [...document.querySelectorAll("#manualTagList .tag-pill")].map(p => p.textContent.replace("#", ""));
  const body = {
    customTitle: document.getElementById("titleField").value,
    notes: document.getElementById("notesField").value,
    manualTags,
    isArchived: document.getElementById("archivedField").checked,
  };
  await api.post(`/api/detail/${d.id}`, body);
  await refreshDetail();
  loadAll();
  showToast("Saved");
}

function copyPaletteForFigma(hexes) {
  const swatch = 96, labelHeight = 22, spacing = 12;
  const canvas = document.createElement("canvas");
  canvas.width = hexes.length * swatch + (hexes.length - 1) * spacing;
  canvas.height = swatch + labelHeight;
  const ctx = canvas.getContext("2d");
  ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.font = "11px -apple-system, sans-serif"; ctx.fillStyle = "#111"; ctx.textAlign = "center";
  hexes.forEach((hex, i) => {
    const x = i * (swatch + spacing);
    ctx.fillStyle = hex;
    roundRect(ctx, x, labelHeight, swatch, swatch, 10);
    ctx.fill();
    ctx.fillStyle = "#111";
    ctx.fillText(hex, x + swatch / 2, labelHeight / 2 + 4);
  });
  canvas.toBlob(async (blob) => {
    try {
      await navigator.clipboard.write([new ClipboardItem({ "image/png": blob })]);
      showToast("Copied palette image");
    } catch { showToast("Couldn't copy image — copying hex codes instead"); navigator.clipboard.writeText(hexes.join(" ")); }
  });
}
function roundRect(ctx, x, y, w, h, r) {
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.arcTo(x + w, y, x + w, y + h, r);
  ctx.arcTo(x + w, y + h, x, y + h, r);
  ctx.arcTo(x, y + h, x, y, r);
  ctx.arcTo(x, y, x + w, y, r);
  ctx.closePath();
}

// ---------- Modal (prompt/confirm replacement) ----------

const modalOverlay = document.getElementById("modalOverlay");
function showPrompt(title, message, initial = "") {
  return new Promise((resolve) => {
    document.getElementById("modalTitle").textContent = title;
    document.getElementById("modalMessage").textContent = message || "";
    document.getElementById("modalMessage").hidden = !message;
    const input = document.getElementById("modalInput");
    input.hidden = false; input.value = initial;
    modalOverlay.hidden = false;
    queueMicrotask(() => { input.focus(); input.select(); });

    const cancel = document.getElementById("modalCancel"), ok = document.getElementById("modalOK");
    const cleanup = () => {
      modalOverlay.hidden = true;
      cancel.removeEventListener("click", onCancel); ok.removeEventListener("click", onOK);
      input.removeEventListener("keydown", onKey);
    };
    const onCancel = () => { cleanup(); resolve(null); };
    const onOK = () => { const v = input.value; cleanup(); resolve(v); };
    const onKey = (e) => { if (e.key === "Enter") onOK(); if (e.key === "Escape") onCancel(); };
    cancel.addEventListener("click", onCancel); ok.addEventListener("click", onOK);
    input.addEventListener("keydown", onKey);
  });
}
function showConfirm(title, message) {
  return new Promise((resolve) => {
    document.getElementById("modalTitle").textContent = title;
    document.getElementById("modalMessage").textContent = message || "";
    document.getElementById("modalMessage").hidden = !message;
    const input = document.getElementById("modalInput");
    input.hidden = true;
    modalOverlay.hidden = false;

    const cancel = document.getElementById("modalCancel"), ok = document.getElementById("modalOK");
    const cleanup = () => { modalOverlay.hidden = true; cancel.removeEventListener("click", onCancel); ok.removeEventListener("click", onOK); };
    const onCancel = () => { cleanup(); resolve(false); };
    const onOK = () => { cleanup(); resolve(true); };
    cancel.addEventListener("click", onCancel); ok.addEventListener("click", onOK);
  });
}

// ---------- Toast ----------

function formatBytes(bytes) {
  if (!bytes) return "0 KB";
  if (bytes >= 1073741824) return `${(bytes / 1073741824).toFixed(1)} GB`;
  if (bytes >= 1048576) return `${(bytes / 1048576).toFixed(bytes >= 104857600 ? 0 : 1)} MB`;
  return `${Math.max(1, Math.round(bytes / 1024))} KB`;
}

// ---------- Matter folder size (toolbar) ----------

async function loadStorage() {
  try {
    const s = await api.get("/api/storage");
    document.getElementById("storageLabel").textContent = s.folderName.toUpperCase();
    document.getElementById("storageSize").textContent = `${formatBytes(s.bytes)} · ${s.files} ${s.files === 1 ? "file" : "files"}`;
    const pill = document.getElementById("storagePill");
    pill.title = `${s.path} — open in Finder`;
    pill.hidden = false;
  } catch { /* the pill just stays hidden */ }
}
document.getElementById("storagePill").addEventListener("click", () => api.post("/api/storage/reveal"));
loadStorage();
setInterval(loadStorage, 20000);

function showToast(message) {
  const host = document.getElementById("toastHost");
  const el = document.createElement("div");
  el.className = "toast"; el.textContent = message;
  host.appendChild(el);
  setTimeout(() => el.remove(), 2200);
}

// ---------- Escaping ----------

function escapeHTML(s) {
  return String(s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}
function escapeAttr(s) { return escapeHTML(s); }
