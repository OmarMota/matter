// Matter — the Wall. Talks only to its own local server (same origin), so
// every fetch() below is a plain relative path.

const state = {
  items: [],
  collections: [],
  membership: {},       // collectionID -> [assetID]
  scope: { kind: "all" }, // {kind:"all"} or {kind:"collection", id}
  kindFilter: "",
  sourceFilter: "",
  sort: "newest",
  dateFilter: "any",
  showArchived: false,
  onlyFavorites: false,
  onlyUnorganized: false,
  query: "",
  cardWidth: 200,
  theme: localStorage.getItem("matter.theme") || "dark",
  selectedID: null,
  detail: null,
  renamingCollectionID: null,
  suggestions: [],
  selected: new Set(),  // asset IDs picked for a bulk action
  selectionAnchor: null,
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
  if (state.scope.kind === "dictation") {
    const [dictation, meetings] = await Promise.all([
      api.get("/api/dictation").catch(() => state.dictation),
      api.get("/api/meetings").catch(() => state.meetings),
    ]);
    state.dictation = dictation;
    state.meetings = meetings;
    if (state.meetingID) state.meetingDetail = await api.get(`/api/meetings/${state.meetingID}`).catch(() => null);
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

async function loadCrashes() {
  try {
    const { count } = await api.get("/api/crashes");
    const row = document.getElementById("crashRow");
    row.hidden = !count;
    row.querySelector("span").textContent = `${count} crash ${count === 1 ? "report" : "reports"} — show in Finder`;
  } catch {}
}
document.getElementById("crashRow").addEventListener("click", () => api.post("/api/crashes/reveal"));
// ---------- About ----------

const aboutOverlay = document.getElementById("aboutOverlay");
async function openAbout() {
  document.getElementById("moreMenu").hidden = true;
  const box = document.getElementById("aboutBox");
  box.innerHTML = `<div class="about-loading"><span class="spinner">${icon("loader-circle")}</span> Measuring…</div>`;
  aboutOverlay.hidden = false;
  const a = await api.get("/api/about").catch(() => null);
  if (!a) { box.innerHTML = `<div class="about-loading">Couldn't read the sizes.</div>`; return; }
  const max = Math.max(1, ...a.rows.map(r => r.bytes));
  box.innerHTML = `
    <div class="about-head">
      <div><div class="eyebrow">About</div><div class="about-title">Matter</div>
      <div class="about-meta">Version ${escapeHTML(a.version)} (${escapeHTML(a.build)})<br>${escapeHTML(a.system)}</div></div>
      <button class="icon-btn" id="aboutClose" data-icon-x>${icon("x")}</button>
    </div>
    <div class="about-total"><span class="eyebrow">Space on this Mac</span><span class="about-total-num">${formatBytes(a.total)}</span></div>
    <div class="about-rows">${a.rows.map(r => `
      <div class="about-row">
        <div class="about-row-text"><span class="about-row-label">${escapeHTML(r.label)}</span>
          <span class="about-row-note">${escapeHTML(r.note || "")}${r.files ? ` · ${r.files.toLocaleString()} ${r.files === 1 ? "file" : "files"}` : ""}</span></div>
        <div class="about-bar"><div style="width:${Math.max(r.bytes ? 2 : 0, r.bytes / max * 100)}%"></div></div>
        <span class="about-size">${formatBytes(r.bytes)}</span>
        <button class="icon-btn" data-reveal="${escapeAttr(r.path)}" title="Show in Finder">${icon("folder-open")}</button>
      </div>`).join("")}</div>
    <div class="about-foot">Everything stays on this Mac. Models can be removed from Finder and downloaded again from Setup.</div>`;
  box.querySelector("#aboutClose").addEventListener("click", () => { aboutOverlay.hidden = true; });
  box.querySelectorAll("[data-reveal]").forEach(b => b.addEventListener("click", () => api.post("/api/about/reveal", { path: b.dataset.reveal })));
}
document.getElementById("aboutBtn").addEventListener("click", openAbout);
aboutOverlay.addEventListener("click", (e) => { if (e.target === aboutOverlay) aboutOverlay.hidden = true; });
document.addEventListener("keydown", (e) => { if (e.key === "Escape" && !aboutOverlay.hidden) aboutOverlay.hidden = true; });

document.getElementById("setupBtn").addEventListener("click", () => { document.getElementById("moreMenu").hidden = true; api.post("/api/setup/show"); });
document.getElementById("reportBtn").addEventListener("click", async () => {
  document.getElementById("moreMenu").hidden = true;
  const { path } = await api.post("/api/report/export");
  showToast(path ? "Report saved to the Desktop" : "Couldn't create the report");
});
loadCrashes();

async function loadAutoImport() {
  try {
    const { enabled } = await api.get("/api/preferences/auto-import");
    document.getElementById("autoImportCheck").checked = enabled;
    const naming = await api.get("/api/preferences/auto-name");
    document.getElementById("autoNameCheck").checked = naming.enabled;
    const capturable = await api.get("/api/preferences/capturable");
    document.getElementById("capturableCheck").checked = capturable.enabled;
  } catch {}
}

// A missing model is one click from the download, in the setup window.
document.getElementById("aiPill").addEventListener("click", () => {
  if (document.getElementById("aiPill").dataset.state === "notInstalled") api.post("/api/setup/show");
});

loadAll();
loadAIStatus();
loadAutoImport();
setInterval(loadAll, 4000);
setInterval(loadAIStatus, 8000);

// ---------- Filtering / sorting ----------

// No tags and in no collection: what still needs sorting.
const isUnorganized = (item) =>
  !item.hasTags && !Object.values(state.membership).some(ids => ids.includes(item.id));

function visibleItems() {
  const inScope = (item) => {
    switch (state.scope.kind) {
      case "all": return true;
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
    && (!state.onlyFavorites || item.isFavorite)
    && (!state.onlyUnorganized || isUnorganized(item))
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
      row.addEventListener("click", () => { closeTool(); state.scope = { kind: "collection", id: coll.id }; renderSidebar(); renderGrid(); });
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
    closeTool();
    state.scope = { kind: row.dataset.scope };
    renderSidebar();
    if (state.scope.kind === "collections" || state.scope.kind === "dictation") loadAll(); else renderGrid();
  });
});

// "#collections" opens straight onto the folders (deep links, screenshots).
if (location.hash === "#collections") state.scope = { kind: "collections" };
if (location.hash.startsWith("#dictation")) state.scope = { kind: "dictation" };

// ---------- Collections (folders, Shelf-style) ----------

function openCollection(id) {
  closeTool();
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
  } else if (state.scope.kind === "dictation") {
    const n = state.dictation?.entries?.length || 0;
    header.innerHTML = `<div><div class="eyebrow">ON DEVICE</div><div class="scope-title">Voice</div></div>
      <span class="scope-meta">${n} ${n === 1 ? "dictation" : "dictations"}</span>`;
    header.hidden = false;
  } else {
    header.hidden = true;
  }
}

function fanHTML(assetIDs) {
  const byID = new Map(state.items.map(i => [i.id, i]));
  const shown = assetIDs.map(id => byID.get(id)).filter(i => i && i.hasThumbnail).slice(0, 3);
  if (!shown.length) return `<div class="fan fan--empty">${icon("folder-open")}</div>`;
  return `<div class="fan fan--${shown.length}">${shown.map((item, i) =>
    `<img class="fan-card fan-card--${i}" src="/media/thumbnail/${item.id}?v=${item.version}" alt="">`).join("")}</div>`;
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
  host.querySelector("#newFolderCard").addEventListener("click", createCollection);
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
const railToggle = document.getElementById("railToggle");
function renderRailToggle() {
  const expanded = railEl.classList.contains("expanded");
  railToggle.innerHTML = icon(expanded ? "panel-left-close" : "panel-left-open");
  railToggle.title = expanded ? "Collapse sidebar" : "Expand sidebar";
}
if (localStorage.getItem("matter.railExpanded") === "1") railEl.classList.add("expanded");
renderRailToggle();
railToggle.addEventListener("click", () => {
  railEl.classList.toggle("expanded");
  localStorage.setItem("matter.railExpanded", railEl.classList.contains("expanded") ? "1" : "0");
  renderRailToggle();
});

document.querySelectorAll("#sidebar [data-tool]").forEach(btn => {
  btn.addEventListener("click", () => openTool(btn.dataset.tool));
});

// Tools only some builds have, listed by the app; they go above Compress.
api.get("/api/extra-tools").then(tools => {
  const rail = document.getElementById("utilityRail");
  for (const t of tools) {
    const btn = document.createElement("button");
    btn.className = "rail-item";
    btn.title = t.title;
    btn.innerHTML = `<span class="rail-icon">${icon(t.icon)}</span><span class="rail-label"></span>`;
    btn.querySelector(".rail-label").textContent = t.label;
    btn.dataset.tool = t.tool;
    btn.addEventListener("click", () => openTool(t.tool));
    rail.insertBefore(btn, rail.firstChild);
  }
}).catch(() => {});

async function createCollection() {
  const name = await showPrompt("New Collection", "Name this collection", "New Collection");
  if (name === null) return null;
  const coll = await api.post("/api/collections", { name: name.trim() || "New Collection" });
  await loadAll();
  return coll;
}

// ---------- Voice (dictation) ----------

state.voiceTab = (() => { try { return localStorage.getItem("matter.voiceTab") || "history"; } catch { return "history"; } })();
state.voiceRawOpen = new Set();
let voiceSignature = "";
// "#dictation/insights" deep-links straight to a tab.
if (location.hash.startsWith("#dictation/")) {
  state.voiceTab = location.hash.split("/")[1];
  // "#dictation/meetings/<id>" opens that meeting's notes.
  if (state.voiceTab === "meetings") state.meetingID = location.hash.split("/")[2] || null;
}
const voiceAudio = new Audio();
let voicePlayingID = null;
voiceAudio.addEventListener("ended", () => { voicePlayingID = null; voiceSignature = ""; renderDictation(); });

const STOPWORDS = new Set(("il lo la i gli le un uno una di a da in con su per tra fra e o ma se che chi non più come anche poi quindi però perché quando dove questo questa questi quello quella sono sei è siamo siete ho hai ha abbiamo avete hanno era essere fare fatto molto tutto tutti tutte cosa cose sia già solo mio mia miei tuo tua suo sua nostro loro me te lui lei noi voi ci vi si ne del della dello dei degli delle al alla allo ai agli alle dal dalla dai nel nella nei nelle sul sulla sui sulle col coi mi ti cioè tipo comunque effettivamente magari ok allora " +
  "the a an and or but if of to in on for with at by from as is are was were be been it this that these those i you he she we they my your our their me not no so do does did have has had will would can could just very really also then than there here what which who how").split(" "));

function voiceWords(text) {
  return (text.toLowerCase().match(/[\p{L}\p{N}']+/gu) || []);
}

// Words the polish removed or replaced: the raw tokens left out of the
// longest common subsequence with the final text.
function correctedWords(raw, text) {
  const a = voiceWords(raw), b = voiceWords(text);
  if (!a.length) return [];
  const dp = Array.from({ length: a.length + 1 }, () => new Uint16Array(b.length + 1));
  for (let i = a.length - 1; i >= 0; i--)
    for (let j = b.length - 1; j >= 0; j--)
      dp[i][j] = a[i] === b[j] ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1]);
  const removed = [];
  let i = 0, j = 0;
  while (i < a.length && j < b.length) {
    if (a[i] === b[j]) { i++; j++; } else if (dp[i + 1][j] >= dp[i][j + 1]) removed.push(a[i++]); else j++;
  }
  while (i < a.length) removed.push(a[i++]);
  return removed;
}

function dayKey(date) { return `${date.getFullYear()}-${date.getMonth()}-${date.getDate()}`; }

function voiceStats(d) {
  const entries = d.entries;
  let words = 0, seconds = 0, corrected = 0, edited = 0;
  const used = new Map(), fixed = new Map(), apps = new Map(), days = new Map();
  for (const e of entries) {
    const w = voiceWords(e.text);
    words += w.length;
    seconds += e.duration || 0;
    if (e.edited) edited++;
    if (e.refined) {
      const removed = correctedWords(e.raw, e.text);
      corrected += removed.length;
      for (const r of removed) if (r.length > 2 && !STOPWORDS.has(r)) fixed.set(r, (fixed.get(r) || 0) + 1);
    }
    for (const t of w) if (t.length > 3 && !STOPWORDS.has(t)) used.set(t, (used.get(t) || 0) + 1);
    const app = e.appName || "Other";
    apps.set(app, (apps.get(app) || 0) + w.length);
    const k = dayKey(new Date(e.date));
    days.set(k, (days.get(k) || 0) + w.length);
  }
  const top = (m) => [...m.entries()].sort((x, y) => y[1] - x[1])[0]?.[0] || null;

  // Streaks: consecutive days with at least one dictation.
  const day = 86400000;
  const today = new Date(); today.setHours(0, 0, 0, 0);
  let current = 0;
  for (let t = days.has(dayKey(today)) ? today.getTime() : today.getTime() - day; days.has(dayKey(new Date(t))); t -= day) current++;
  let longest = 0, run = 0;
  const sorted = [...new Set(entries.map(e => { const x = new Date(e.date); x.setHours(0, 0, 0, 0); return x.getTime(); }))].sort((a, b) => a - b);
  sorted.forEach((t, idx) => { run = idx && t - sorted[idx - 1] <= day * 1.5 ? run + 1 : 1; longest = Math.max(longest, run); });

  return {
    words, corrected, edited, current, longest, days, apps,
    wpm: seconds > 5 ? Math.round(words / (seconds / 60)) : 0,
    minutesSaved: Math.max(0, Math.round(words / 40 - seconds / 60)), // vs. typing at 40 wpm
    mostUsed: top(used), mostFixed: top(fixed),
  };
}

function compact(n) { return n >= 10000 ? `${(n / 1000).toFixed(n >= 100000 ? 0 : 1)}K` : n.toLocaleString(); }

function renderDictation() {
  const host = document.getElementById("dictationView");
  const d = state.dictation;
  if (!d) { host.innerHTML = ""; return; }
  // Polling must not wipe a text being edited or a button being pressed.
  if (host.contains(document.activeElement) && document.activeElement !== document.body) return;
  const signature = JSON.stringify([d, state.voiceTab, state.query, [...state.voiceRawOpen], voicePlayingID,
    state.voiceTab === "meetings" ? [state.meetings, state.meetingID, state.meetingDetail, state.transcriptOpen, [...openParts]] : null]);
  if (signature === voiceSignature && host.childElementCount) return;
  voiceSignature = signature;

  const stats = voiceStats(d);
  const tabs = [["history", "History"], ["meetings", "Meetings"], ["insights", "Insights"], ["voice", "Your voice"], ["settings", "Settings"]];
  const tabBar = `<div class="voice-tabs"><div class="segmented segmented--labels" id="voiceTabs">${tabs.map(([k, l]) =>
    `<button data-tab="${k}" class="${state.voiceTab === k ? "active" : ""}">${l}</button>`).join("")}</div></div>`;

  const body = { history: voiceHistoryHTML, meetings: voiceMeetingsHTML, insights: voiceInsightsHTML, voice: voiceProfileHTML, settings: voiceSettingsHTML }[state.voiceTab] || voiceHistoryHTML;
  // The notes panel scrolls on its own: a re-render of the same meeting
  // (the poll, opening the transcript) must leave it where the reader was.
  const panel = host.querySelector(".meeting-detail");
  const kept = panel && { id: panel.dataset.detail, top: panel.scrollTop, left: panel.scrollLeft };
  host.innerHTML = voiceSetupHTML(d) + tabBar + body(d, stats);
  const next = host.querySelector(".meeting-detail");
  if (kept && next && kept.id && next.dataset.detail === kept.id) { next.scrollTop = kept.top; next.scrollLeft = kept.left; }
  wireVoice(host, d);
}

function voiceSetupHTML(d) {
  const warn = !d.accessibility ? `<div class="dict-card dict-setup"><div class="dict-setup-text"><div class="dict-setup-title">Allow Accessibility</div>
      <div class="dict-setup-note">Matter needs it to hear Ctrl and paste into other apps.</div></div>
      <button class="pill" data-dict="accessibility">Open Settings</button></div>` : "";
  switch (d.modelState) {
    case "ready": return warn;
    case "downloading": {
      const pct = Math.round((d.modelProgress || 0) * 100);
      return `<div class="dict-card dict-setup"><div class="dict-setup-text">
        <div class="dict-setup-title">Downloading the speech model… ${pct}%</div>
        <div class="dict-setup-note">Whisper large-v3 turbo, about 630 MB. One time only; after this, dictation never goes online.</div>
        <div class="dict-progress"><div style="width:${pct}%"></div></div></div></div>` + warn;
    }
    case "loading": return `<div class="dict-card dict-setup"><span class="spinner">${icon("loader-circle")}</span><div class="dict-setup-text">
        <div class="dict-setup-title">Preparing the model for this Mac…</div>
        <div class="dict-setup-note">The first time, macOS compiles it for the Neural Engine. It can take a minute or two.</div></div></div>` + warn;
    case "failed": return `<div class="dict-card dict-setup"><div class="dict-setup-text">
        <div class="dict-setup-title">Setup didn't finish</div><div class="dict-setup-note">${escapeHTML(d.modelError || "")}</div></div>
        <button class="pill pill--invert" data-dict="prepare">Try again</button></div>` + warn;
    default: return `<div class="dict-card dict-setup"><div class="dict-setup-text">
        <div class="dict-setup-title">Set up dictation</div>
        <div class="dict-setup-note">Downloads Whisper (about 630 MB) once. Speech is transcribed on this Mac and polished by the same local model that describes your images — nothing is sent anywhere.</div></div>
        <button class="pill pill--invert" data-dict="prepare">${icon("download")} Set up</button></div>` + warn;
  }
}

function voiceHistoryHTML(d, stats) {
  const q = state.query.trim().toLowerCase();
  const entries = q ? d.entries.filter(e => e.text.toLowerCase().includes(q) || (e.appName || "").toLowerCase().includes(q)) : d.entries;
  const dayLabel = (date) => {
    const today = new Date(), y = new Date(Date.now() - 86400000);
    if (date.toDateString() === today.toDateString()) return "Today";
    if (date.toDateString() === y.toDateString()) return "Yesterday";
    return date.toLocaleDateString(undefined, { weekday: "short", day: "numeric", month: "short", year: date.getFullYear() === today.getFullYear() ? undefined : "numeric" });
  };
  const groups = [];
  for (const e of entries) {
    const label = dayLabel(new Date(e.date));
    if (!groups.length || groups[groups.length - 1].label !== label) groups.push({ label, items: [] });
    groups[groups.length - 1].items.push(e);
  }
  const rows = groups.map(g => `<div class="eyebrow dict-day">${escapeHTML(g.label)}</div><div class="voice-group">${g.items.map(e => {
    const time = new Date(e.date).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
    const timing = e.transcribeSeconds != null
      ? `${e.transcribeSeconds.toFixed(1)}s${e.polishSeconds != null ? ` + ${e.polishSeconds.toFixed(1)}s` : ""}` : null;
    const tags = [e.appName, e.refined ? "polished" : null, e.edited ? "edited" : null,
      e.cancelled ? "esc · not pasted" : e.inserted ? null : "clipboard", e.meetingTitle ? `in ${e.meetingTitle}` : null, timing].filter(Boolean);
    const playing = voicePlayingID === e.id;
    return `<div class="voice-row" data-id="${e.id}">
      <div class="voice-time">${escapeHTML(time)}<div class="voice-tags">${tags.map(escapeHTML).join("<br>")}</div></div>
      <div class="voice-body">
        <div class="dict-text" contenteditable="plaintext-only" spellcheck="false" data-edit="${e.id}">${escapeHTML(e.text)}</div>
        ${state.voiceRawOpen.has(e.id) ? `<div class="dict-raw"><span class="eyebrow">As spoken</span><div>${escapeHTML(e.raw)}</div></div>` : ""}
      </div>
      <div class="voice-actions">
        ${e.hasAudio ? `<button class="icon-btn" data-play="${e.id}" title="${playing ? "Stop" : "Play"}">${icon(playing ? "square" : "play")}</button>` : ""}
        <button class="icon-btn" data-copy="${e.id}" title="Copy">${icon("copy")}</button>
        <button class="icon-btn" data-more="${e.id}" title="More">${icon("more-horizontal")}</button>
      </div></div>`;
  }).join("")}</div>`).join("");

  const empty = q ? `<div class="dict-empty">Nothing matches “${escapeHTML(state.query)}”.</div>`
    : `<div class="dict-empty">Nothing dictated yet. Hold <span class="kbd">Ctrl</span> anywhere and start talking.</div>`;
  const summary = `<aside class="voice-summary">
      <div class="voice-summary-stats">
        <div><span class="voice-num">${compact(stats.words)}</span> words</div>
        <div><span class="voice-num">${stats.wpm || "—"}</span> wpm</div>
        <div><span class="voice-num">${stats.current}</span> day streak</div>
      </div>
      <button class="voice-summary-profile" data-tab-jump="voice">
        <span class="eyebrow">Voice profile</span>
        <span class="voice-summary-name">${escapeHTML(d.profile?.name || "Not written yet")}</span>
      </button>
    </aside>`;
  return `<div class="voice-history"><div class="voice-list">${rows || empty}</div>${summary}</div>`;
}

function duration(seconds) {
  const m = Math.round(seconds / 60);
  return m < 1 ? "<1 min" : m < 60 ? `${m} min` : `${Math.floor(m / 60)} h ${m % 60} min`;
}

function clock(seconds) {
  const s = Math.max(0, Math.floor(seconds));
  const pad = (n) => String(n).padStart(2, "0");
  return s >= 3600 ? `${Math.floor(s / 3600)}:${pad(Math.floor(s % 3600 / 60))}:${pad(s % 60)}` : `${Math.floor(s / 60)}:${pad(s % 60)}`;
}

const MEETING_STATUS = { transcribing: "Transcribing…", summarizing: "Writing notes…", failed: "Needs attention", recording: "Recording" };
// Parts of the selected meeting's transcript that are open, by start time.
const openParts = new Set();

function voiceMeetingsHTML() {
  const m = state.meetings;
  if (!m) return `<div class="dict-empty">Loading…</div>`;
  const now = m.recording
    ? `<div class="dict-card meeting-live"><span class="live-dot"></span>
        <div class="dict-setup-text"><div class="dict-setup-title">Taking notes${m.recording.app ? ` · ${escapeHTML(m.recording.app)}` : ""}</div>
        <div class="dict-setup-note">Recording your microphone and what the Mac plays. Stop when the call ends.</div>
        ${meetingProgressHTML(m.recording)}</div>
        <span class="meeting-clock" data-since="${escapeAttr(m.recording.startedAt)}">${clock((Date.now() - new Date(m.recording.startedAt)) / 1000)}</span>
        <button class="pill pill--invert" data-meet="stop">${icon("square")} Stop</button></div>`
    : `<div class="dict-card meeting-idle">${icon("calendar")}
        <div class="dict-setup-text"><div class="dict-setup-title">No meeting right now</div>
        <div class="dict-setup-note">${m.suggest ? "When a call starts — camera or mic busy with a meeting on screen — the pill offers to take notes." : "Automatic suggestions are off."}</div></div>
        <button class="pill pill--invert" data-meet="start" ${m.speechReady ? "" : "disabled"}>${icon("mic")} Start notes</button></div>`;
  const setup = !m.speechReady ? `<div class="voice-note meeting-warn">Set up dictation first: notes use the same speech model.</div>`
    : !m.writerReady ? `<div class="voice-note meeting-warn">Install the writing model (Settings) to get notes; without it you get the transcript.</div>` : "";
  const settings = `<label class="switch-row meeting-toggle"><span>Offer to take notes when a call starts</span><input type="checkbox" class="switch" data-meet-setting="suggest" ${m.suggest ? "checked" : ""}></label>`;

  const groups = [];
  for (const item of m.recording ? [m.recording, ...m.meetings] : m.meetings) {
    const date = new Date(item.startedAt);
    const label = date.toLocaleDateString(undefined, { weekday: "short", month: "short", day: "numeric" });
    if (!groups.length || groups[groups.length - 1].label !== label) groups.push({ label, items: [] });
    groups[groups.length - 1].items.push(item);
  }
  const list = groups.map(g => `<div class="eyebrow dict-day">${escapeHTML(g.label)}</div>${g.items.map(item => {
    const time = new Date(item.startedAt).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
    const status = MEETING_STATUS[item.status];
    return `<button class="meeting-row ${state.meetingID === item.id ? "active" : ""}" data-meeting="${item.id}">
      <span class="meeting-icon">${["recording", "transcribing", "summarizing"].includes(item.status) ? icon("loader-circle", "icon-spin") : icon("file-text")}</span>
      <span class="meeting-row-text"><span class="meeting-row-title">${escapeHTML(item.title)}</span>
      <span class="meeting-row-meta">${escapeHTML(time)} · ${duration(item.duration)}${item.app ? ` · ${escapeHTML(item.app)}` : ""}${status ? ` · ${status}` : ""}</span></span></button>`;
  }).join("")}`).join("") || `<div class="dict-empty">Past meeting notes show up here.</div>`;

  return `<div class="meetings">
      <div class="meetings-main">${now}${setup}${settings}<div class="meetings-list">${list}</div></div>
      <aside class="meeting-detail" data-detail="${escapeAttr(state.meetingID || "")}">${meetingDetailHTML()}</aside>
    </div>`;
}

/// How far the transcript of the meeting being recorded has got.
function meetingProgressHTML(item) {
  const elapsed = (Date.now() - new Date(item.startedAt)) / 1000;
  const upTo = item.transcribedUntil || 0;
  return `<div class="meeting-progress"><span>${upTo ? `Transcribed up to ${clock(upTo)}` : "First part at the next pause after 3 min"}</span>
    <span class="meeting-progress-bar"><i style="width:${Math.min(100, Math.round(upTo / Math.max(1, elapsed) * 100))}%"></i></span></div>`;
}

/// The transcript in the parts it was written in, each with its title;
/// a meeting from before parts existed shows its turns in one list.
function meetingTranscriptHTML(md) {
  const turn = sg => `<div class="turn turn--${sg.speaker}"><span class="turn-meta">${sg.speaker === "me" ? "Me" : "Others"} · ${clock(sg.start)}</span><span>${escapeHTML(sg.text)}</span></div>`;
  if (!md.parts) {
    return md.segments?.length ? `<div class="meeting-section">
      <button class="meeting-transcript-toggle" data-meet="transcript"><span class="eyebrow">Transcript · ${md.segments.length} ${md.segments.length === 1 ? "turn" : "turns"}</span>${icon(state.transcriptOpen ? "chevron-left" : "chevron-right")}</button>
      ${state.transcriptOpen ? `<div class="meeting-transcript">${md.segments.map(turn).join("")}</div>` : ""}
    </div>` : "";
  }
  const upTo = md.parts.length ? md.parts[md.parts.length - 1].end : 0;
  const parts = md.parts.map((p, i) => {
    const turns = md.segments.filter(sg => sg.start >= p.start && sg.start < p.end);
    const open = openParts.has(p.start);
    return `<div class="part ${open ? "open" : ""}">
      <button class="part-head" data-part="${p.start}" aria-expanded="${open}"><span class="part-time">${clock(p.start)} – ${clock(p.end)}</span>
        <span class="part-title ${p.title ? "" : "part-title--plain"}">${escapeHTML(p.title || (turns.length ? `Part ${i + 1}` : `Part ${i + 1} · nothing said`))}</span>${icon("chevron-right")}</button>
      ${open ? `<div class="part-body meeting-transcript">${turns.map(turn).join("")}</div>` : ""}</div>`;
  }).join("");
  const pending = md.status === "recording"
    ? `<div class="part part--pending"><div class="part-head"><span class="part-time">${clock(upTo)} – now</span><span class="part-title">Listening — written at the next pause</span></div></div>`
    : md.status === "transcribing"
    ? `<div class="part part--pending"><div class="part-head"><span class="part-time">${clock(upTo)} – end</span><span class="part-title">Transcribing this part…</span>${icon("loader-circle", "icon-spin")}</div></div>`
    : "";
  if (!parts && !pending) return "";
  return `<div class="meeting-section"><div class="eyebrow">Transcript · ${md.parts.length} ${md.parts.length === 1 ? "part" : "parts"}</div>
    <div class="meeting-parts">${parts}${pending}</div></div>`;
}

function meetingDetailHTML() {
  const md = state.meetingDetail;
  if (!state.meetingID || !md) return `<div class="meeting-detail-empty">Select a meeting to read its notes.</div>`;
  const when = new Date(md.startedAt);
  const ended = md.endedAt ? new Date(md.endedAt) : new Date();
  const n = md.notes;
  const busy = md.status === "transcribing" || md.status === "summarizing";
  const recording = md.status === "recording";
  const section = (label, body) => body ? `<div class="meeting-section"><div class="eyebrow">${label}</div>${body}</div>` : "";
  const bullets = (items) => items?.length ? `<ul>${items.map(t => `<li>${escapeHTML(t)}</li>`).join("")}</ul>` : "";
  const actions = n?.actionItems?.length ? `<ul class="meeting-actions">${n.actionItems.map(a =>
    `<li><span class="check-box"></span><span>${escapeHTML(a.task)}${a.owner ? ` <em>— ${escapeHTML(a.owner)}</em>` : ""}</span></li>`).join("")}</ul>` : "";
  const dictated = md.dictated?.length ? `<div class="meeting-section"><div class="eyebrow">Dictated notes</div>${md.dictated.map(x =>
      `<div class="meeting-dictated"><span class="turn-meta">${new Date(x.date).toLocaleString(undefined, { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" })}</span>
        <span>${escapeHTML(x.text)}</span><button class="icon-btn" data-unassign="${x.id}" title="Remove from this meeting">${icon("x")}</button></div>`).join("")}</div>` : "";
  const transcript = meetingTranscriptHTML(md);

  return `<div class="meeting-detail-head">
      <div class="meeting-detail-title" contenteditable="plaintext-only" spellcheck="false" role="textbox" aria-label="Meeting title" title="Click to rename" data-meet-title>${escapeHTML(md.title)}</div>
      <div class="meeting-detail-meta">${when.toLocaleDateString(undefined, { weekday: "long", day: "numeric", month: "long" })} · ${when.toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" })} · ${duration((ended - when) / 1000)}</div>
      <div class="meeting-detail-actions">
        ${n ? `<button class="pill" data-meet="copy-notes">${icon("copy")} Notes</button>` : ""}
        ${md.segments?.length ? `<button class="pill" data-meet="copy-transcript">${icon("copy")} Transcript</button>` : ""}
        ${(md.segments?.length || md.dictated?.length) && !busy && !recording ? `<button class="pill" data-meet="summarize">${icon("sparkles")} ${n ? "Rewrite notes" : "Write notes"}</button>` : ""}
        ${(md.segments?.length || md.dictated?.length) && !busy && !recording ? `<button class="pill" data-meet="prompt">${icon("list-checks")} ${md.prompt ? "Rewrite prompt" : "Generate prompt"}</button>` : ""}
        ${md.status === "failed" ? `<button class="pill pill--invert" data-meet="process">Process again</button>` : ""}
        ${recording ? "" : `<button class="icon-btn icon-btn--danger" data-meet="delete" title="Delete">${icon("trash-2")}</button>`}
      </div>
    </div>
    ${busy ? `<div class="meeting-busy"><span class="spinner">${icon("loader-circle")}</span>${md.parts && md.status === "transcribing"
      ? "Transcribing the last minutes, then writing the notes." : `${MEETING_STATUS[md.status]} This runs on your Mac; a one-hour call takes a few minutes.`}</div>` : ""}
    ${md.error ? `<div class="voice-note meeting-warn">${escapeHTML(md.error)}</div>` : ""}
    ${section("Overview", n?.overview ? `<p>${escapeHTML(n.overview)}</p>` : "")}
    ${section("Decisions", bullets(n?.decisions))}
    ${section("Action items", actions)}
    ${section("Key points", bullets(n?.topics))}
    ${md.prompt ? `<div class="meeting-section"><div class="meeting-section-head"><span class="eyebrow">Prompt · what to do next</span>
      <button class="icon-btn" data-meet="copy-prompt" title="Copy the prompt">${icon("copy")}</button></div>
      <p class="meeting-prompt">${escapeHTML(md.prompt)}</p></div>` : ""}
    ${dictated}
    ${transcript}`;
}

function openMeeting(id) {
  state.voiceTab = "meetings";
  try { localStorage.setItem("matter.voiceTab", "meetings"); } catch {}
  state.meetingID = id;
  state.transcriptOpen = false;
  openParts.clear();
  state.meetingDetail = null;
  voiceSignature = "";
  loadAll();
}

function wireMeetings(host) {
  const reload = async () => { voiceSignature = ""; await loadAll(); };
  host.querySelectorAll("[data-unassign]").forEach(b => b.addEventListener("click", async () => {
    b.blur();
    await api.post(`/api/dictation/entries/${b.dataset.unassign}/meeting`, { meetingID: null });
    reload();
  }));
  host.querySelectorAll("[data-meeting]").forEach(b => b.addEventListener("click", async () => {
    b.blur();
    if (state.meetingID !== b.dataset.meeting) openParts.clear();
    state.meetingID = b.dataset.meeting;
    state.transcriptOpen = false;
    state.meetingDetail = await api.get(`/api/meetings/${state.meetingID}`).catch(() => null);
    voiceSignature = ""; renderDictation();
  }));
  host.querySelectorAll("[data-part]").forEach(b => b.addEventListener("click", () => {
    b.blur();
    const start = Number(b.dataset.part);
    openParts.has(start) ? openParts.delete(start) : openParts.add(start);
    voiceSignature = ""; renderDictation();
  }));
  // The title is renamed in place: Enter saves, Esc puts it back, an empty title is not saved.
  host.querySelectorAll("[data-meet-title]").forEach(el => {
    const original = el.textContent;
    el.addEventListener("keydown", (e) => {
      if (e.key === "Enter") { e.preventDefault(); el.blur(); }
      if (e.key === "Escape") { el.textContent = original; el.blur(); }
    });
    el.addEventListener("blur", async () => {
      const title = el.textContent.replace(/\s+/g, " ").trim();
      if (!title) { el.textContent = original; showToast("A meeting needs a title — kept the old one"); return; }
      if (title === original) return;
      await api.post(`/api/meetings/${state.meetingID}/rename`, { title });
      showToast("Meeting renamed");
      await reload();
    });
  });
  host.querySelectorAll("[data-meet-setting]").forEach(input => input.addEventListener("change", async () => {
    state.meetings = await api.post("/api/meetings/settings", { suggest: input.checked });
    input.blur(); voiceSignature = ""; renderDictation();
  }));
  host.querySelectorAll("[data-meet]").forEach(b => b.addEventListener("click", async () => {
    b.blur();
    const id = state.meetingID;
    switch (b.dataset.meet) {
      case "start":
        state.meetings = await api.post("/api/meetings/start", {});
        // The meeting opens beside the list, its parts filling in as the call runs.
        if (state.meetings?.recording) { state.meetingID = state.meetings.recording.id; openParts.clear(); }
        break;
      case "stop": {
        const recordingID = state.meetings?.recording?.id;
        state.meetings = await api.post("/api/meetings/stop");
        if (recordingID && state.meetingID !== recordingID) { state.meetingID = recordingID; state.transcriptOpen = false; openParts.clear(); }
        break;
      }
      case "transcript": state.transcriptOpen = !state.transcriptOpen; break;
      case "copy-notes": await api.post(`/api/meetings/${id}/copy`, { what: "notes" }); showToast("Notes copied as Markdown"); return;
      case "copy-prompt": await api.post(`/api/meetings/${id}/copy`, { what: "prompt" }); showToast("Prompt copied"); return;
      case "copy-transcript": await api.post(`/api/meetings/${id}/copy`, { what: "transcript" }); showToast("Transcript copied"); return;
      case "prompt": await api.post(`/api/meetings/${id}/prompt`); break;
      case "summarize": await api.post(`/api/meetings/${id}/summarize`); break;
      case "process": await api.post(`/api/meetings/${id}/process`); break;
      case "delete":
        if (!await showConfirm("Delete this meeting?", "Removes the notes, the transcript and both recordings.")) return;
        await api.del(`/api/meetings/${id}`);
        state.meetingID = null; state.meetingDetail = null;
        break;
    }
    reload();
  }));
}

// The live clock ticks without re-rendering the view.
setInterval(() => {
  document.querySelectorAll(".meeting-clock[data-since]").forEach(el => {
    el.textContent = clock((Date.now() - new Date(el.dataset.since)) / 1000);
  });
}, 1000);

function voiceInsightsHTML(d, stats) {
  // WPM gauge: a half circle filled up to 200 wpm.
  const frac = Math.min(1, stats.wpm / 200);
  const arc = (f) => { const a = Math.PI * (1 - f); return `${70 + 56 * Math.cos(a)} ${70 - 56 * Math.sin(a)}`; };
  const gauge = `<svg viewBox="0 0 140 80" class="voice-gauge"><path d="M14 70 A56 56 0 0 1 126 70" class="gauge-track"/>
      ${frac > 0 ? `<path d="M14 70 A56 56 0 0 1 ${arc(frac)}" class="gauge-fill"/>` : ""}</svg>`;

  const appRows = [...stats.apps.entries()].sort((a, b) => b[1] - a[1]).slice(0, 6);
  const appTotal = appRows.reduce((s, [, n]) => s + n, 0) || 1;
  const bars = appRows.map(([app, n]) => {
    const pct = Math.round(n / appTotal * 100);
    return `<div class="voice-bar-row"><div class="voice-bar" style="width:${Math.max(pct * 0.6, 7)}%"><div><span>${pct}%</span></div></div>
      <span class="voice-bar-label">${escapeHTML(app)} · ${compact(n)} words</span></div>`;
  }).join("") || `<div class="dict-setup-note">Apps show up here once you dictate into them.</div>`;

  // Heatmap: the last 22 weeks, Sunday-first columns, white at five opacities.
  const weeks = 22, day = 86400000;
  const end = new Date(); end.setHours(0, 0, 0, 0);
  const start = new Date(end.getTime() - ((weeks - 1) * 7 + end.getDay()) * day);
  const max = Math.max(1, ...stats.days.values());
  let cells = "", months = "";
  let lastMonth = -1;
  for (let w = 0; w < weeks; w++) {
    const colStart = new Date(start.getTime() + w * 7 * day);
    if (colStart.getMonth() !== lastMonth) {
      lastMonth = colStart.getMonth();
      months += `<span style="grid-column:${w + 1}">${colStart.toLocaleDateString(undefined, { month: "short" })}</span>`;
    }
    for (let r = 0; r < 7; r++) {
      const date = new Date(colStart.getTime() + r * day);
      const n = date > end ? -1 : stats.days.get(dayKey(date)) || 0;
      const level = n < 0 ? "future" : n === 0 ? 0 : Math.min(4, Math.ceil(n / max * 4));
      cells += `<span class="heat heat--${level}" style="grid-column:${w + 1};grid-row:${r + 1}" title="${date.toLocaleDateString()} · ${Math.max(n, 0)} words"></span>`;
    }
  }
  const weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"].map(x => `<span>${x}</span>`).join("");

  return `<div class="voice-grid voice-grid--3">
      <div class="dict-card voice-stat"><div class="voice-big">${stats.wpm || "—"}</div><div class="eyebrow">Words per minute</div>${gauge}
        <div class="voice-note">${stats.wpm ? `About ${Math.max(1, Math.round(stats.wpm / 40 * 10) / 10)}× typing speed` : "Measured while you speak"}</div></div>
      <div class="dict-card voice-stat"><div class="voice-big">${compact(stats.corrected + stats.edited)}</div><div class="eyebrow">Fixes made</div>
        <hr class="voice-rule"><div class="voice-line"><b>${compact(stats.corrected)}</b> words polished by local AI</div>
        <div class="voice-line"><b>${stats.edited}</b> ${stats.edited === 1 ? "dictation" : "dictations"} edited by you</div></div>
      <div class="dict-card voice-stat"><div class="voice-big">${compact(stats.words)}</div><div class="eyebrow">Total words dictated</div>
        <hr class="voice-rule"><div class="voice-line"><b>${d.entries.length}</b> dictations</div>
        <div class="voice-line"><b>${stats.minutesSaved}</b> minutes saved vs. typing</div></div>
    </div>
    <div class="voice-grid voice-grid--2">
      <div class="dict-card"><div class="voice-card-head"><div class="voice-title">Where you dictate</div><span class="eyebrow">${stats.apps.size} apps</span></div>${bars}</div>
      <div class="dict-card"><div class="voice-card-head"><div class="voice-title">${stats.current} day streak</div><span class="eyebrow">Longest ${stats.longest} ${stats.longest === 1 ? "day" : "days"}</span></div>
        <div class="heatmap"><div class="heat-days">${weekdays}</div><div><div class="heat-months" style="grid-template-columns:repeat(${weeks},1fr)">${months}</div>
        <div class="heat-grid" style="grid-template-columns:repeat(${weeks},1fr)">${cells}</div></div></div>
        <div class="heat-legend">Less <span class="heat heat--0"></span><span class="heat heat--1"></span><span class="heat heat--2"></span><span class="heat heat--3"></span><span class="heat heat--4"></span> More</div></div>
    </div>`;
}

// The coach: what to work on, written by the local model with the profile.
function voiceCoachHTML(c, d) {
  if (!c) return `<div class="dict-card voice-coach"><div class="eyebrow">Coach</div>
      <div class="voice-coach-message">No feedback yet.</div>
      <div class="voice-hero-text">Rewrite the profile and the local model also reads how you speak — dictations and your turns in meetings — and tells you what to work on.</div></div>`;
  const strengths = c.strengths?.length ? `<div class="voice-coach-strengths"><span class="eyebrow">What works</span>${c.strengths.map(t => `<span>${escapeHTML(t)}</span>`).join("")}</div>` : "";
  const improve = (c.improve || []).map((x, i) => `<li><span class="voice-coach-n">${i + 1}</span><div>
      ${x.area ? `<div class="eyebrow">${escapeHTML(x.area)}</div>` : ""}
      <div class="voice-coach-obs">${escapeHTML(x.observation)}</div>
      ${x.tip ? `<div class="voice-coach-tip"><span>Try</span>${escapeHTML(x.tip)}</div>` : ""}</div></li>`).join("");
  return `<div class="dict-card voice-coach"><div class="eyebrow">Coach</div>
      <div class="voice-coach-message">${escapeHTML(c.message)}</div>
      ${improve ? `<div class="eyebrow voice-coach-head">To work on</div><ol class="voice-coach-list">${improve}</ol>` : ""}
      ${strengths}</div>`;
}

// Counted on what Whisper heard, before any polish.
function voiceSpeakingHTML(m) {
  if (!m || !m.words) return `<div class="voice-stack"></div>`;
  const list = (items) => items.map(x => `${escapeHTML(x.word)} ×${x.count}`).join(" · ");
  const per100 = m.words ? (m.fillers / m.words * 100) : 0;
  const fact = (value, label, note) => `<div class="dict-card voice-fact"><div class="voice-fact-value">${value}</div><div class="eyebrow">${label}</div>${note ? `<div class="voice-fact-note">${note}</div>` : ""}</div>`;
  return `<div class="voice-stack">
      ${fact(m.swears.toLocaleString(), "Swear words", m.swears ? list(m.topSwears) : "Clean so far")}
      ${fact(`${per100.toFixed(1)}<small> / 100 words</small>`, "Filler words", m.topFillers.length ? list(m.topFillers) : "")}
      ${fact(`${Math.round(m.sentenceWords)}<small> words</small>`, "Average sentence", `${Math.round(m.longSentences * 100)}% over 30 words · ${m.repeats} repeated words`)}
    </div>`;
}

// Day by day: the last 14 days of each number as bars, the latest day against the days before it.
function voiceDaysHTML(days) {
  if (!days?.length) return "";
  const byDay = new Map(days.map(x => [x.day, x]));
  const iso = (date) => `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, "0")}-${String(date.getDate()).padStart(2, "0")}`;
  const today = new Date(); today.setHours(0, 0, 0, 0);
  const span = Array.from({ length: 14 }, (_, i) => new Date(today.getFullYear(), today.getMonth(), today.getDate() - 13 + i));
  const latest = days[days.length - 1];
  const before = days.slice(0, -1).slice(-7);
  const latestDate = new Date(`${latest.day}T00:00`);
  const when = latest.day === iso(today) ? "Today" : latestDate.toLocaleDateString(undefined, { weekday: "short", day: "numeric", month: "short" });
  const row = (label, unit, value, digits) => {
    const shown = (x) => value(x).toFixed(digits);
    const usable = (x) => x && value(x) > 0;
    const max = Math.max(...span.map(date => usable(byDay.get(iso(date))) ? value(byDay.get(iso(date))) : 0), 0.0001);
    const bars = span.map(date => {
      const x = byDay.get(iso(date));
      const name = date.toLocaleDateString(undefined, { weekday: "short", day: "numeric", month: "short" });
      if (!usable(x)) return `<span class="day-bar day-bar--empty" title="${name} · nothing measured"></span>`;
      return `<span class="day-bar${x.day === latest.day ? " day-bar--latest" : ""}" style="height:${Math.max(6, Math.round(value(x) / max * 100))}%" title="${name} · ${shown(x)} ${unit} · ${x.words.toLocaleString()} words"></span>`;
    }).join("");
    const past = before.filter(usable);
    let change = "First day measured";
    if (!usable(latest)) change = "Not measured";
    else if (past.length) {
      const average = past.reduce((sum, x) => sum + value(x), 0) / past.length;
      const diff = value(latest) - average;
      change = Math.abs(diff) < Math.pow(10, -digits) / 2 ? `Same as the ${past.length === 1 ? "day" : `${past.length} days`} before`
        : `${diff > 0 ? "+" : "−"}${Math.abs(diff).toFixed(digits)} vs. the ${past.length === 1 ? "day" : `${past.length} days`} before`;
    }
    return `<div class="day-row"><div class="day-row-text"><div class="eyebrow">${label}</div>
        <div class="voice-fact-value">${usable(latest) ? shown(latest) : "—"}<small> ${unit}</small></div>
        <div class="voice-fact-note">${change}</div></div>
      <div class="day-bars">${bars}</div></div>`;
  };
  return `<div class="dict-card voice-days"><div class="voice-card-head"><div class="voice-title">Day by day</div>
      <span class="eyebrow">${when} · ${latest.words.toLocaleString()} words · last 14 days</span></div>
      <div class="day-rows">
        ${row("Pace", "words / min", x => x.wordsPerMinute, 0)}
        ${row("Filler words", "/ 100 words", x => x.fillersPer100, 1)}
        ${row("Average sentence", "words", x => x.sentenceWords, 0)}
        ${row("Distinct words", "/ 100 words", x => x.variety, 0)}
      </div></div>`;
}

function voiceProfileHTML(d, stats) {
  const p = d.profile;
  const total = d.totalWords || 0;
  const remaining = d.wordsUntilProfileUpdate;
  const span = p ? 2000 : 150;
  const progress = Math.max(0, Math.min(100, 100 - remaining / span * 100));
  const status = d.profileGenerating ? "Writing your profile with the local model…"
    : remaining === 0 ? "Ready for a new portrait" : `Next update in ${remaining.toLocaleString()} more words`;
  const head = `<div class="dict-progress voice-progress"><div style="width:${progress}%"></div></div>
    <div class="voice-progress-meta"><span>${p ? `Created ${new Date(p.createdAt).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" })}` : `${total.toLocaleString()} words so far`}</span>
    <span>${escapeHTML(status)} <button class="pill" data-dict="profile" ${d.profileGenerating || total < 150 ? "disabled" : ""}>${icon("sparkles")} ${p ? "Rewrite" : "Write it now"}</button></span></div>
    ${d.profileError ? `<div class="voice-note">${escapeHTML(d.profileError)}</div>` : ""}`;

  if (!p) {
    return head + `<div class="dict-card voice-hero"><div class="eyebrow">Voice profile</div><div class="voice-hero-name">Not written yet</div>
      <div class="voice-hero-text">After about 150 dictated words, the local model reads your dictations and describes how you talk: what you use your voice for, the phrase you repeat, when you're at your best. It refreshes every 2,000 words.</div></div>` + voiceDaysHTML(d.speakingDays);
  }
  return head + `<div class="dict-card voice-hero"><div class="voice-hero-name">${escapeHTML(p.name)}</div><div class="eyebrow">Voice profile</div>
      <div class="voice-hero-text">${escapeHTML(p.summary)}</div></div>
    <div class="voice-grid voice-grid--coach">${voiceCoachHTML(p.coach, d)}${voiceSpeakingHTML(d.speaking)}</div>
    ${voiceDaysHTML(d.speakingDays)}
    <div class="voice-grid voice-grid--2">
      <div class="voice-stack">
        <div class="dict-card voice-fact"><div class="voice-fact-value">${p.catchphrase ? `“${escapeHTML(p.catchphrase.replace(/^["“]|["”]$/g, ""))}”` : "—"}</div><div class="eyebrow">Catchphrase</div></div>
        <div class="dict-card voice-fact"><div class="voice-fact-value">${stats.mostUsed ? `“${escapeHTML(stats.mostUsed)}”` : "—"}</div><div class="eyebrow">Most used word</div></div>
        <div class="dict-card voice-fact"><div class="voice-fact-value">${stats.mostFixed ? `“${escapeHTML(stats.mostFixed)}”` : "—"}</div><div class="eyebrow">Most corrected word</div></div>
      </div>
      <div class="dict-card voice-peak"><span class="voice-peak-icon">${icon("history")}</span>
        <div class="voice-hero-name">${escapeHTML(p.peak || "—")}</div><div class="eyebrow">Your peak time</div>
        <div class="voice-hero-text">${escapeHTML(p.peakNote)}</div></div>
    </div>`;
}

function voiceSettingsHTML(d) {
  const names = Object.fromEntries(d.supportedLanguages.map(l => [l.code, l.name]));
  const chosen = d.languages.map(code => `<button class="pill" data-lang-remove="${code}" ${d.languages.length > 1 ? "" : "disabled"} title="${d.languages.length > 1 ? "Remove" : "At least one language"}">${escapeHTML(names[code] || code)}${d.languages.length > 1 ? ` ${icon("x")}` : ""}</button>`).join("");
  const more = d.supportedLanguages.filter(l => !d.languages.includes(l.code));
  const add = more.length ? `<select class="select dict-lang-add" id="dictLangAdd"><option value="">Add language…</option>${more.map(l => `<option value="${l.code}">${escapeHTML(l.name)}</option>`).join("")}</select>` : "";
  return `<div class="dict-card dict-settings">
      <label class="switch-row"><span>Dictate with Ctrl</span><input type="checkbox" class="switch" data-setting="enabled" ${d.enabled ? "checked" : ""}></label>
      <label class="switch-row"><span>Keep the widget on screen — drag it to any edge</span><input type="checkbox" class="switch" data-setting="widget" ${d.widget ? "checked" : ""}></label>
      <label class="switch-row"><span>Polish in my style with local AI${d.refinerAvailable ? "" : " — model not installed"}</span><input type="checkbox" class="switch" data-setting="refine" ${d.refine ? "checked" : ""} ${d.refinerAvailable ? "" : "disabled"}></label>
      <div class="dict-row"><span>Fast polish model<span class="dict-sub">Qwen3 4B, text only · 2.1 GB · about twice as fast</span></span>${
        d.textModelState === "installed" ? `<span class="eyebrow">Installed</span>`
        : d.textModelState === "downloading" ? `<span class="eyebrow">Downloading ${Math.round((d.textModelProgress || 0) * 100)}%</span>`
        : `<button class="pill" data-dict="textmodel">${icon("download")} ${d.textModelState.startsWith("failed") ? "Retry" : "Install"}</button>`}</div>
      <div class="dict-row"><span>Languages<span class="dict-sub">${d.languages.length > 1 ? "Whisper picks among these — in meetings, every half minute" : "Everything is written in this language"}</span></span><div class="dict-langs" id="dictLangs">${chosen}${add}</div></div>
      ${d.microphone === "denied" ? `<div class="dict-warn">The microphone is blocked for Matter in System Settings → Privacy &amp; Security.</div>` : ""}
    </div>
    <div class="dict-hint"><span><span class="kbd">Ctrl</span> hold to dictate</span><span><span class="kbd">Ctrl</span><span class="kbd">Ctrl</span> hands-free</span><span><span class="kbd">Ctrl</span> again to stop · <span class="kbd">Esc</span> keeps it here without pasting</span></div>
    <div class="dict-card dict-settings">
      <div class="dict-row"><span>History, recordings and voice profile stay on this Mac.</span><button class="pill" data-dict="clear">${icon("trash-2")} Clear history</button></div>
    </div>`;
}

function wireVoice(host, d) {
  const refresh = () => { voiceSignature = ""; renderDictation(); };
  if (state.voiceTab === "meetings") wireMeetings(host);
  host.querySelectorAll("#voiceTabs button, [data-tab-jump]").forEach(b => b.addEventListener("click", () => {
    state.voiceTab = b.dataset.tab || b.dataset.tabJump;
    try { localStorage.setItem("matter.voiceTab", state.voiceTab); } catch {}
    b.blur(); refresh();
  }));
  host.querySelectorAll('[data-dict="prepare"]').forEach(b => b.addEventListener("click", async () => { b.blur(); await api.post("/api/dictation/prepare"); loadAll(); }));
  host.querySelectorAll('[data-dict="textmodel"]').forEach(b => b.addEventListener("click", async () => { b.blur(); await api.post("/api/dictation/text-model/install"); loadAll(); }));
  host.querySelectorAll('[data-dict="accessibility"]').forEach(b => b.addEventListener("click", () => { b.blur(); api.post("/api/dictation/accessibility"); }));
  host.querySelectorAll('[data-dict="profile"]').forEach(b => b.addEventListener("click", async () => {
    b.blur(); state.dictation = await api.post("/api/dictation/profile/refresh"); refresh();
  }));
  host.querySelectorAll('[data-dict="clear"]').forEach(b => b.addEventListener("click", async () => {
    b.blur();
    if (!await showConfirm("Clear dictation history?", "Removes every dictation and its recording from this Mac.")) return;
    await api.post("/api/dictation/clear"); loadAll();
  }));
  host.querySelectorAll("[data-setting]").forEach(input => input.addEventListener("change", async () => {
    state.dictation = await api.post("/api/dictation/settings", { [input.dataset.setting]: input.checked });
    input.blur(); refresh();
  }));
  const setLanguages = async (languages) => { state.dictation = await api.post("/api/dictation/settings", { languages }); refresh(); };
  host.querySelectorAll("[data-lang-remove]").forEach(b => b.addEventListener("click", () => {
    b.blur(); setLanguages(d.languages.filter(code => code !== b.dataset.langRemove));
  }));
  host.querySelector("#dictLangAdd")?.addEventListener("change", (e) => {
    const code = e.target.value;
    e.target.blur();
    if (code) setLanguages([...d.languages, code]);
  });
  host.querySelectorAll("[data-play]").forEach(b => b.addEventListener("click", () => {
    b.blur();
    if (voicePlayingID === b.dataset.play) { voiceAudio.pause(); voicePlayingID = null; }
    else { voiceAudio.src = `/api/dictation/audio/${b.dataset.play}`; voiceAudio.play(); voicePlayingID = b.dataset.play; }
    refresh();
  }));
  host.querySelectorAll("[data-copy]").forEach(b => b.addEventListener("click", () => {
    b.blur(); api.post(`/api/dictation/copy/${b.dataset.copy}`); showToast("Copied");
  }));
  const entryMenu = (id) => {
    const entry = d.entries.find(x => x.id === id);
    if (!entry) return [];
    const items = [];
    if (entry.raw !== entry.text) items.push({ label: state.voiceRawOpen.has(id) ? "Hide original" : "Show as spoken", action: () => {
      state.voiceRawOpen.has(id) ? state.voiceRawOpen.delete(id) : state.voiceRawOpen.add(id); refresh();
    } });
    items.push({ label: "Copy as spoken", action: () => { navigator.clipboard.writeText(entry.raw); showToast("Copied"); } });
    // Add to a meeting: the most recent ones, newest first.
    if (entry.meetingID) {
      items.push({ label: `Open “${entry.meetingTitle || "Meeting"}”`, action: () => openMeeting(entry.meetingID) });
      items.push({ label: "Remove from meeting", action: async () => {
        await api.post(`/api/dictation/entries/${id}/meeting`, { meetingID: null }); loadAll();
      } });
    }
    const meetings = (state.meetings?.meetings || []).filter(m => m.id !== entry.meetingID).slice(0, 6);
    for (const m of meetings) items.push({ label: `Add to “${m.title}”`, action: async () => {
      await api.post(`/api/dictation/entries/${id}/meeting`, { meetingID: m.id });
      showToast(`Added to “${m.title}”`); loadAll();
    } });
    items.push({ label: "New discussion from this", action: async () => {
      const created = await api.post(`/api/dictation/entries/${id}/discussion`);
      if (created?.id) openMeeting(created.id);
    } });
    items.push({ label: "Delete", danger: true, action: async () => { await api.del(`/api/dictation/entries/${id}`); loadAll(); } });
    return items;
  };
  host.querySelectorAll("[data-more]").forEach(b => b.addEventListener("click", (e) => {
    b.blur();
    const r = b.getBoundingClientRect();
    showContextMenu(Math.min(r.left, window.innerWidth - 180), r.bottom + 4, entryMenu(b.dataset.more));
    e.stopPropagation();
  }));
  host.querySelectorAll(".voice-row[data-id]").forEach(row => row.addEventListener("contextmenu", (e) => {
    if (e.target.closest("[contenteditable]") && window.getSelection()?.toString()) return; // keep Copy for a selection
    e.preventDefault();
    showContextMenu(e.clientX, e.clientY, entryMenu(row.dataset.id));
  }));
  host.querySelectorAll("[data-edit]").forEach(el => {
    const original = el.textContent;
    el.addEventListener("keydown", (e) => { if (e.key === "Escape") { el.textContent = original; el.blur(); } });
    el.addEventListener("blur", async () => {
      const text = el.textContent.trim();
      if (!text || text === original) return;
      await api.post(`/api/dictation/entries/${el.dataset.edit}`, { text });
      showToast("Saved — Matter will learn from it");
      loadAll();
    });
  });
}

// Download/setup and profile writing move faster than the library's 4s poll.
setInterval(() => {
  const s = state.dictation;
  const meetingBusy = state.voiceTab === "meetings" && (state.meetings?.meetings || []).some(m => m.status === "transcribing" || m.status === "summarizing");
  if (state.scope.kind === "dictation" && s && (s.modelState === "downloading" || s.modelState === "loading" || s.profileGenerating || s.textModelState === "downloading" || meetingBusy)) loadAll();
}, 1000);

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
  // Keep the whole menu in the window: open upward / leftward when there is
  // no room below / right of the click, and scroll if the window is shorter.
  const margin = 8;
  menu.style.maxHeight = (window.innerHeight - margin * 2) + "px";
  menu.style.overflowY = "auto";
  const r = menu.getBoundingClientRect();
  let left = x, top = y;
  if (left + r.width > window.innerWidth - margin) left = Math.max(margin, x - r.width);
  if (top + r.height > window.innerHeight - margin) top = Math.max(margin, y - r.height);
  if (top + r.height > window.innerHeight - margin) top = Math.max(margin, window.innerHeight - margin - r.height);
  menu.style.left = left + "px";
  menu.style.top = top + "px";
  const dismiss = (e) => { if (!menu.contains(e.target)) { menu.remove(); document.removeEventListener("mousedown", dismiss); } };
  document.addEventListener("mousedown", dismiss);
}

// ---------- Grid ----------

let sourceSignature = "";
function renderSourceOptions() {
  const domains = [...new Set(state.items.map(i => i.sourceDomain).filter(Boolean))].sort();
  if (!domains.includes(state.sourceFilter)) state.sourceFilter = "";
  const signature = JSON.stringify([domains, state.sourceFilter]);
  if (signature === sourceSignature) return;
  sourceSignature = signature;
  document.getElementById("sourceGroup").hidden = domains.length === 0;
  const host = document.getElementById("sourceChips");
  host.innerHTML = ["", ...domains].map(d =>
    `<button data-value="${escapeAttr(d)}" class="${d === state.sourceFilter ? "active" : ""}" title="${escapeAttr(d || "Any source")}">${escapeHTML(d || "Any")}</button>`).join("");
}

function linkProvider(domain) {
  if (!domain) return "generic";
  const d = domain.toLowerCase();
  if (d.includes("youtube.com") || d.includes("youtu.be")) return "youtube";
  if (d.includes("x.com") || d.includes("twitter.com")) return "x";
  return "generic";
}

let gridSignature = "";
function renderGrid() {
  if (state.scope.kind === "tool") return renderTool();
  const grid = document.getElementById("grid");
  const empty = document.getElementById("emptyState");
  const collectionsView = document.getElementById("collectionsView");
  renderScopeHeader();
  const dictationView = document.getElementById("dictationView");
  dictationView.hidden = state.scope.kind !== "dictation";
  // Image/video/doc tabs mean nothing for dictations.
  document.getElementById("kindFilter").hidden = state.scope.kind === "dictation";
  if (state.scope.kind === "dictation") {
    grid.hidden = true; empty.hidden = true; collectionsView.hidden = true;
    document.getElementById("zoomPill").hidden = true;
    pruneSelection([]);
    renderDictation();
    return;
  }
  if (state.scope.kind === "collections") {
    grid.hidden = true; empty.hidden = true; collectionsView.hidden = false;
    document.getElementById("zoomPill").hidden = true;
    pruneSelection([]);
    renderCollections();
    return;
  }
  collectionsView.hidden = true;
  const visible = visibleItems();
  document.getElementById("zoomPill").hidden = visible.length === 0;
  if (!visible.length) pruneSelection(visible);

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
  pruneSelection(visible);
  const gap = 2;
  const count = Math.max(1, Math.floor((grid.clientWidth + gap) / (state.cardWidth + gap)));
  // The poll calls this every few seconds: rebuild only when what the cards
  // show changed, so a hover preview that is playing keeps playing.
  const signature = JSON.stringify([count, state.cardWidth, [...state.selected],
    visible.map(i => [i.id, i.version, i.title, i.isFavorite, i.isArchived, i.hasThumbnail])]);
  if (signature === gridSignature && grid.childElementCount) return;
  gridSignature = signature;
  grid.innerHTML = "";
  const columns = Array.from({ length: count }, () => document.createElement("div"));
  columns.forEach(col => { col.className = "masonry-col"; grid.appendChild(col); });
  visible.forEach((item, i) => columns[i % count].appendChild(buildCard(item)));
}

// Column count depends on the grid's actual width, so a window resize (or
// the rail expanding/collapsing) needs a re-layout, not just a style tweak.
new ResizeObserver(() => renderGrid()).observe(document.getElementById("content"));

function buildCard(item) {
  const card = document.createElement("div");
  card.className = "card" + (item.isArchived ? " archived" : "") + (state.selected.has(item.id) ? " selected" : "");
  card.dataset.id = item.id;

  const media = document.createElement("div");
  media.className = "card-media";
  const isLinkPreview = item.isLinkPreview;

  if (item.hasThumbnail) {
    const img = document.createElement("img");
    img.src = `/media/thumbnail/${item.id}?v=${item.version}`;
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
      video.src = `/media/original/${item.id}?v=${item.version}`;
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

  const check = document.createElement("span");
  check.className = "badge-check"; check.innerHTML = icon("check");
  media.appendChild(check);

  card.appendChild(media);

  card.addEventListener("click", (e) => {
    // ⌘-click toggles, ⇧-click extends; once something is selected, a
    // plain click keeps selecting instead of opening.
    if (e.shiftKey && state.selectionAnchor) { selectRange(state.selectionAnchor, item.id); return; }
    if (e.metaKey || e.ctrlKey || e.shiftKey || state.selected.size) { toggleSelected(item.id); return; }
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
  if (state.selected.size > 1 && state.selected.has(item.id)) { showBulkMenu(x, y); return; }
  const items = [
    { label: "Copy", action: () => { api.post(`/api/copy/${item.id}`); showToast("Copied"); } },
    { label: state.selected.has(item.id) ? "Deselect" : "Select", action: () => toggleSelected(item.id) },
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
function isTypingTarget(el) { return el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.isContentEditable); }

document.querySelectorAll("#kindFilter button").forEach(btn => {
  btn.addEventListener("click", () => {
    document.querySelectorAll("#kindFilter button").forEach(b => b.classList.remove("active"));
    btn.classList.add("active");
    state.kindFilter = btn.dataset.kind;
    renderGrid();
  });
});
// Chip groups behave like a segmented control: one active value each.
function wireChips(hostID, key) {
  const host = document.getElementById(hostID);
  host.addEventListener("click", (e) => {
    const btn = e.target.closest("button[data-value]");
    if (!btn) return;
    host.querySelectorAll("button").forEach(b => b.classList.toggle("active", b === btn));
    state[key] = btn.dataset.value;
    if (key === "sourceFilter") sourceSignature = "";
    renderGrid();
  });
}
wireChips("sortChips", "sort");
wireChips("dateChips", "dateFilter");
wireChips("sourceChips", "sourceFilter");
document.getElementById("archivedToggle").addEventListener("change", (e) => {
  state.showArchived = e.target.checked;
  renderGrid();
});
// A dot on the Filters button while a toggle hides part of the library.
const markFiltered = () => document.getElementById("filtersBtn")
  .classList.toggle("is-filtered", state.onlyFavorites || state.onlyUnorganized);
document.getElementById("favoritesToggle").addEventListener("change", (e) => {
  state.onlyFavorites = e.target.checked;
  markFiltered();
  renderGrid();
});
document.getElementById("unorganizedToggle").addEventListener("change", (e) => {
  state.onlyUnorganized = e.target.checked;
  markFiltered();
  renderGrid();
});
document.getElementById("cardSize").addEventListener("input", (e) => {
  state.cardWidth = Number(e.target.value);
  renderGrid();
});
document.getElementById("searchInput").addEventListener("input", (e) => {
  state.query = e.target.value;
  if (state.scope.kind === "dictation") { state.voiceTab = "history"; voiceSignature = ""; }
  renderGrid();
});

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
document.getElementById("capturableCheck").addEventListener("change", (e) => {
  api.post("/api/preferences/capturable", { enabled: e.target.checked });
});

// ---------- Selection & bulk actions ----------

// Actions only ever touch what's on screen: a filter or search change drops
// whatever it hides from the selection.
function pruneSelection(visible) {
  const ids = new Set(visible.map(i => i.id));
  for (const id of state.selected) if (!ids.has(id)) state.selected.delete(id);
  renderSelectionBar();
}

function setSelection(ids) {
  state.selected = new Set(ids);
  syncSelectionClasses();
}

function toggleSelected(id) {
  if (state.selected.has(id)) state.selected.delete(id); else state.selected.add(id);
  state.selectionAnchor = id;
  syncSelectionClasses();
}

function selectRange(fromID, toID) {
  const ids = visibleItems().map(i => i.id);
  const a = ids.indexOf(fromID), b = ids.indexOf(toID);
  if (a < 0 || b < 0) { toggleSelected(toID); return; }
  for (const id of ids.slice(Math.min(a, b), Math.max(a, b) + 1)) state.selected.add(id);
  syncSelectionClasses();
}

function clearSelection() { setSelection([]); state.selectionAnchor = null; }

function syncSelectionClasses() {
  document.querySelectorAll("#grid .card").forEach(card => card.classList.toggle("selected", state.selected.has(card.dataset.id)));
  renderSelectionBar();
}

function renderSelectionBar() {
  const bar = document.getElementById("selectionBar");
  const n = state.selected.size;
  bar.hidden = n === 0;
  document.getElementById("content").classList.toggle("selecting", n > 0);
  if (!n) return;
  document.getElementById("selectionCount").textContent = `${n} selected`;
  const items = selectedItems();
  const allFav = items.length && items.every(i => i.isFavorite);
  const allArchived = items.length && items.every(i => i.isArchived);
  document.getElementById("selFavorite").title = allFav ? "Remove from favorites" : "Favorite";
  document.getElementById("selArchive").title = allArchived ? "Unarchive" : "Archive";
}

function selectedItems() { return state.items.filter(i => state.selected.has(i.id)); }

async function bulk(work) {
  await Promise.all(selectedItems().map(work));
  await loadAll();
}

async function bulkCopy() {
  const ids = [...state.selected];
  if (!ids.length) return;
  await api.post("/api/copy-many", { ids });
  showToast(ids.length === 1 ? "Copied" : `Copied ${ids.length} files`);
}

async function bulkFavorite() {
  const items = selectedItems();
  const value = !items.every(i => i.isFavorite);
  await bulk(i => api.post(`/api/favorite/${i.id}`, { value }));
  showToast(value ? `Favorited ${items.length}` : `Unfavorited ${items.length}`);
}

async function bulkArchive() {
  const items = selectedItems();
  const value = !items.every(i => i.isArchived);
  await bulk(i => api.post(`/api/archive/${i.id}`, { value }));
  showToast(`${value ? "Archived" : "Unarchived"} ${items.length}`);
  if (value && !state.showArchived) clearSelection();
}

async function bulkDelete() {
  const n = state.selected.size;
  if (!n) return;
  const ok = await showConfirm(`Delete ${n} ${n === 1 ? "item" : "items"}?`, "This removes them from the Base permanently.");
  if (!ok) return;
  const ids = [...state.selected];
  clearSelection();
  await Promise.all(ids.map(id => api.del(`/api/assets/${id}`)));
  await loadAll();
  showToast(`Deleted ${n}`);
}

async function bulkAddToCollection(collID) {
  const n = state.selected.size;
  await bulk(i => api.post(`/api/collections/${collID}/members/${i.id}`, { value: true }));
  const coll = state.collections.find(c => c.id === collID);
  showToast(`Added ${n} to “${coll?.name || "collection"}”`);
}

function showCollectionPicker(x, y) {
  showContextMenu(x, y, [
    ...state.collections.map(coll => ({ label: coll.name, action: () => bulkAddToCollection(coll.id) })),
    { label: "New Collection…", action: async () => { const coll = await createCollection(); if (coll?.id) bulkAddToCollection(coll.id); } },
  ]);
}

function showBulkMenu(x, y) {
  const items = selectedItems();
  showContextMenu(x, y, [
    { label: `Copy ${items.length}`, action: bulkCopy },
    { label: items.every(i => i.isFavorite) ? "Remove Favorite" : "Favorite", action: bulkFavorite },
    { label: "Add to Collection…", action: () => showCollectionPicker(x, y) },
    { label: items.every(i => i.isArchived) ? "Unarchive" : "Archive", action: bulkArchive },
    { label: "Deselect All", action: clearSelection },
    { label: `Delete ${items.length} from Base`, danger: true, action: bulkDelete },
  ]);
}

document.getElementById("selAll").addEventListener("click", () => setSelection(visibleItems().map(i => i.id)));
document.getElementById("selCopy").addEventListener("click", bulkCopy);
document.getElementById("selFavorite").addEventListener("click", bulkFavorite);
document.getElementById("selArchive").addEventListener("click", bulkArchive);
document.getElementById("selDelete").addEventListener("click", bulkDelete);
document.getElementById("selClear").addEventListener("click", clearSelection);
document.getElementById("selCollection").addEventListener("click", (e) => {
  const r = e.currentTarget.getBoundingClientRect();
  showCollectionPicker(r.left, r.top - 8 - 32 * (state.collections.length + 1));
});

document.addEventListener("keydown", (e) => {
  if (!overlay.hidden || !modalOverlay.hidden || isTypingTarget(e.target) || ["collections", "dictation", "tool"].includes(state.scope.kind)) return;
  if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "a") {
    e.preventDefault();
    setSelection(visibleItems().map(i => i.id));
  } else if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "c" && state.selected.size) {
    e.preventDefault();
    bulkCopy();
  } else if (e.key === "Escape" && state.selected.size) {
    clearSelection();
  } else if ((e.key === "Backspace" || e.key === "Delete") && state.selected.size) {
    e.preventDefault();
    bulkDelete();
  }
});

// Rubber-band selection: drag anywhere on the grid (on a card too — cards
// don't drag) to select every card the rectangle touches. Coordinates are
// kept in the scroll container's content space so the band survives
// auto-scrolling past the visible edge.
(() => {
  const content = document.getElementById("content");
  const band = document.getElementById("marquee");
  let drag = null;

  const toContent = (clientX, clientY) => {
    const r = content.getBoundingClientRect();
    return { x: clientX - r.left + content.scrollLeft, y: clientY - r.top + content.scrollTop };
  };

  function update() {
    const r = content.getBoundingClientRect();
    const p = toContent(drag.clientX, drag.clientY);
    const left = Math.min(drag.start.x, p.x), right = Math.max(drag.start.x, p.x);
    const top = Math.min(drag.start.y, p.y), bottom = Math.max(drag.start.y, p.y);
    if (!drag.active) {
      if (right - left < 5 && bottom - top < 5) return;
      drag.active = true;
      band.hidden = false;
    }
    band.style.left = (left - content.scrollLeft + r.left) + "px";
    band.style.top = (Math.max(top - content.scrollTop, 0) + r.top) + "px";
    band.style.width = (right - left) + "px";
    band.style.height = (Math.min(bottom - content.scrollTop, r.height) - Math.max(top - content.scrollTop, 0)) + "px";

    const next = new Set(drag.base);
    for (const card of content.querySelectorAll("#grid .card")) {
      const c = card.getBoundingClientRect();
      const cl = c.left - r.left + content.scrollLeft, ct = c.top - r.top + content.scrollTop;
      if (cl < right && cl + c.width > left && ct < bottom && ct + c.height > top) next.add(card.dataset.id);
    }
    state.selected = next;
    syncSelectionClasses();
  }

  content.addEventListener("mousedown", (e) => {
    if (e.button !== 0 || state.scope.kind === "collections" || state.scope.kind === "dictation" || e.target.closest("button, input, a, video[controls]")) return;
    // Without this WebKit starts its own selection (or an image drag) under
    // the band, tinting every card it crosses grey.
    e.preventDefault();
    window.getSelection()?.removeAllRanges();
    drag = {
      start: toContent(e.clientX, e.clientY), clientX: e.clientX, clientY: e.clientY, active: false,
      base: e.metaKey || e.ctrlKey || e.shiftKey ? new Set(state.selected) : new Set(),
    };
    drag.timer = setInterval(() => {
      if (!drag?.active) return;
      const r = content.getBoundingClientRect();
      const edge = 40;
      const dy = drag.clientY < r.top + edge ? -(r.top + edge - drag.clientY) : drag.clientY > r.bottom - edge ? drag.clientY - (r.bottom - edge) : 0;
      if (dy) { content.scrollTop += Math.max(-30, Math.min(30, dy / 2)); update(); }
    }, 16);
  });

  window.addEventListener("mousemove", (e) => {
    if (!drag) return;
    drag.clientX = e.clientX; drag.clientY = e.clientY;
    update();
    if (drag.active) e.preventDefault();
  });

  window.addEventListener("mouseup", () => {
    if (!drag) return;
    clearInterval(drag.timer);
    if (drag.active) {
      band.hidden = true;
      suppressClickUntil = Date.now() + 100;
    }
    drag = null;
  });

  // The mouseup that ends a drag still fires a click on whatever card it
  // landed on; that click isn't a request to open or toggle the card.
  let suppressClickUntil = 0;
  window.addEventListener("click", (e) => {
    if (Date.now() < suppressClickUntil) { e.stopPropagation(); e.preventDefault(); }
  }, { capture: true });

  // A plain click on empty grid space clears the selection, as in Finder.
  content.addEventListener("click", (e) => {
    if (!e.target.closest(".card") && !e.metaKey && !e.shiftKey && state.selected.size) clearSelection();
  });
})();

// ---------- Drag & drop upload ----------

const dropOverlay = document.getElementById("dropOverlay");
let dragDepth = 0;
const isFileDrag = (e) => [...(e.dataTransfer?.types || [])].includes("Files");
const hideDropOverlay = () => { dragDepth = 0; dropOverlay.hidden = true; };
// Only files dragged in from outside light the frame up.
window.addEventListener("dragenter", (e) => {
  if (!isFileDrag(e)) return;
  e.preventDefault(); dragDepth++; dropOverlay.hidden = false;
});
window.addEventListener("dragover", (e) => e.preventDefault());
window.addEventListener("dragleave", (e) => {
  // Out of the window (no element to go to): it is over, whatever the count says.
  if (!e.relatedTarget) return hideDropOverlay();
  dragDepth = Math.max(0, dragDepth - 1);
  if (dragDepth === 0) dropOverlay.hidden = true;
});
// A drag that ended outside the window or was cancelled never sends its last
// dragleave; the pointer moving again (no drag runs then) clears the frame.
window.addEventListener("dragend", hideDropOverlay);
window.addEventListener("mousemove", () => { if (!dropOverlay.hidden) hideDropOverlay(); });
window.addEventListener("mousedown", () => { if (!dropOverlay.hidden) hideDropOverlay(); });
window.addEventListener("blur", hideDropOverlay);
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
  // Closing stops the media and lets the next open build it fresh.
  const media = document.getElementById("detailMedia");
  media.innerHTML = "";
  delete media.dataset.key;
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

// Text you can select on the picture itself: each recognised line becomes a
// transparent line of real text, stretched over the place where it is drawn.
//
// Dragging on an empty part of the picture — or anywhere, after the area
// button — draws an area: only that part is read, closer up, and only its
// text can be selected. A click outside the area, or Esc, reads the whole
// picture again.
let pictureText = null;

async function addTextLayer(media, img, id, key) {
  await img.decode().catch(() => {});
  if (media.dataset.key !== key || !img.isConnected) return;
  const layer = document.createElement("div");
  layer.className = "text-layer";
  const box = document.createElement("div");
  box.className = "text-area";
  box.hidden = true;
  layer.appendChild(box);
  media.appendChild(layer);

  let spans = [], area = null, request = 0;
  const place = (el, r) => Object.assign(el.style, { left: `${r.x * 100}%`, top: `${r.y * 100}%`, width: `${r.w * 100}%`, height: `${r.h * 100}%` });
  // The layer covers exactly the picture, wherever the window puts it.
  const fit = () => {
    const width = img.offsetWidth, height = img.offsetHeight;
    if (!width) return;
    Object.assign(layer.style, { left: `${img.offsetLeft}px`, top: `${img.offsetTop}px`, width: `${width}px`, height: `${height}px` });
    for (const [span, line] of spans) {
      span.style.fontSize = `${line.height * height}px`;
      span.style.transform = "";
      const natural = span.offsetWidth;
      if (natural) span.style.transform = `scaleX(${(line.width * width) / natural})`;
    }
  };
  const show = (lines) => {
    spans.forEach(([span]) => span.remove());
    spans = lines.map(line => {
      const span = document.createElement("span");
      span.textContent = line.text;
      span.style.left = `${line.x * 100}%`;
      span.style.top = `${line.y * 100}%`;
      layer.appendChild(span);
      return [span, line];
    });
    fit();
  };
  const read = async (next) => {
    area = next;
    box.hidden = !area;
    if (area) place(box, area);
    window.getSelection().removeAllRanges();
    show([]);
    const mine = ++request;
    const query = area ? `?x=${area.x}&y=${area.y}&w=${area.w}&h=${area.h}` : "";
    const found = await api.get(`/api/text-lines/${id}${query}`).catch(() => null);
    if (mine === request && layer.isConnected) show(found?.lines || []);
  };
  const button = document.getElementById("detailArea");
  const choose = (on) => { layer.classList.toggle("choosing", on); button.classList.toggle("active", on); };

  layer.addEventListener("mousedown", (e) => {
    if (e.button !== 0) return;
    const choosing = layer.classList.contains("choosing");
    if (e.target.closest("span") && !choosing) return; // on text: a text selection
    e.preventDefault();
    const r = layer.getBoundingClientRect();
    const at = (ev) => ({ x: clamp01((ev.clientX - r.left) / r.width), y: clamp01((ev.clientY - r.top) / r.height) });
    const from = at(e);
    let drawn = null;
    const move = (ev) => {
      const to = at(ev);
      drawn = { x: Math.min(from.x, to.x), y: Math.min(from.y, to.y), w: Math.abs(to.x - from.x), h: Math.abs(to.y - from.y) };
      box.hidden = false;
      place(box, drawn);
    };
    const up = () => {
      document.removeEventListener("mousemove", move);
      document.removeEventListener("mouseup", up);
      choose(false);
      // Too small to be an area: a click, which goes back to the whole picture.
      const real = drawn && drawn.w * r.width > 8 && drawn.h * r.height > 8;
      if (real) read(drawn);
      else if (area) read(null);
      else { box.hidden = true; window.getSelection().removeAllRanges(); }
    };
    document.addEventListener("mousemove", move);
    document.addEventListener("mouseup", up);
  });

  new ResizeObserver(fit).observe(media);
  choose(false);
  pictureText = {
    layer,
    hasArea: () => !!area,
    isChoosing: () => layer.classList.contains("choosing"),
    choose,
    clear: () => { choose(false); if (area) read(null); },
    selectAll: () => {
      if (!spans.length) return;
      const range = document.createRange();
      range.setStartBefore(spans[0][0]);
      range.setEndAfter(spans[spans.length - 1][0]);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
    },
  };
  read(null);
}
const clamp01 = (v) => Math.max(0, Math.min(1, v));
const livePictureText = () => (pictureText?.layer.isConnected && !overlay.hidden ? pictureText : null);

document.getElementById("detailArea").addEventListener("click", (e) => {
  e.currentTarget.blur();
  const text = livePictureText();
  if (text) text.choose(!text.isChoosing());
});

// Esc leaves the area before it closes the picture; ⌘A selects the text shown.
document.addEventListener("keydown", (e) => {
  const text = livePictureText();
  if (!text || isTypingTarget(e.target)) return;
  if (e.key === "Escape" && (text.hasArea() || text.isChoosing())) {
    e.stopPropagation();
    text.clear();
  } else if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "a") {
    e.preventDefault();
    e.stopPropagation();
    text.selectAll();
  }
}, true);

// The selection, when it is text of the picture.
function pictureSelection() {
  const selection = window.getSelection();
  const node = selection.anchorNode;
  const element = node?.nodeType === Node.ELEMENT_NODE ? node : node?.parentElement;
  return !selection.isCollapsed && element?.closest(".text-layer") ? selection : null;
}

// Copying from the picture: one line of the picture per line of text.
document.addEventListener("copy", (e) => {
  const selection = pictureSelection();
  if (!selection) return;
  const parts = [...selection.getRangeAt(0).cloneContents().querySelectorAll("span")].map(s => s.textContent).filter(Boolean);
  e.clipboardData.setData("text/plain", parts.length ? parts.join("\n") : selection.toString());
  e.preventDefault();
});

// ⌘C on text selected in the picture, also where the web view gets no Copy from the menu.
document.addEventListener("keydown", (e) => {
  if (!(e.metaKey && e.key.toLowerCase() === "c")) return;
  const selection = pictureSelection();
  if (!selection) return;
  document.execCommand("copy");
});

let paletteCount = 4;

function renderDetail() {
  const d = state.detail;
  if (!d) return;
  const ids = siblingIDs();
  const i = ids.indexOf(state.selectedID);
  document.getElementById("detailPrev").disabled = i <= 0;
  document.getElementById("detailNext").disabled = i < 0 || i >= ids.length - 1;

  // The detail refreshes with every poll; rebuild the media only when it is a
  // different file (another asset, or a new version after an edit), so a
  // video that is playing keeps playing.
  const media = document.getElementById("detailMedia");
  const mediaKey = `${d.id}:${d.version}:${d.kind}`;
  if (media.dataset.key !== mediaKey) {
    media.dataset.key = mediaKey;
    media.innerHTML = "";
    document.getElementById("detailArea").hidden = d.kind === "video" || d.kind === "document";
    if (d.kind === "video") {
      const video = document.createElement("video");
      video.src = `/media/original/${d.id}?v=${d.version}`;
      video.controls = true; video.autoplay = false;
      media.appendChild(video);
    } else if (d.kind === "document") {
      // WebKit renders PDFs inline; other documents show their Quick Look page.
      const isPDF = (d.facts?.format || "").toUpperCase() === "PDF";
      const el = document.createElement(isPDF ? "iframe" : "img");
      el.src = isPDF ? `/media/original/${d.id}?v=${d.version}` : `/media/thumbnail/${d.id}?v=${d.version}`;
      el.className = isPDF ? "detail-document" : "";
      media.appendChild(el);
    } else {
      const img = document.createElement("img");
      img.src = `/media/original/${d.id}?v=${d.version}`;
      media.appendChild(img);
      addTextLayer(media, img, d.id, mediaKey);
    }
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
  if (bytes >= 1099511627776) return `${(bytes / 1099511627776).toFixed(1)} TB`;
  if (bytes >= 1073741824) return `${(bytes / 1073741824).toFixed(1)} GB`;
  if (bytes >= 1048576) return `${(bytes / 1048576).toFixed(bytes >= 104857600 ? 0 : 1)} MB`;
  return `${Math.max(1, Math.round(bytes / 1024))} KB`;
}

// ---------- Matter folder size (toolbar) ----------

async function loadStorage() {
  try {
    const s = await api.get("/api/storage");
    // The mark stands in for the name; the folder is named on hover.
    document.getElementById("storagePill").title = `Open the ${s.folderName} folder in Finder`;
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
