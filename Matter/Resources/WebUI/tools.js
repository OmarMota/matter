// Tools inside the Wall. A tool in the sidebar opens on the right like any
// other section: a head (name, what it does, "Open in window") and a stage.
// Web tools load in the stage; native ones are laid over it by the app,
// which gets the stage's rectangle (WallToolHost). Leaving the section hides
// the tool without stopping it: a tool still recording gets a dot in the
// rail. Tools not listed here still open their own window.

const INLINE_TOOLS = {
  "compress-pdf": { title: "Compress", icon: "file-archive", note: "Make PDFs and images lighter; Word files become PDF first.", url: "/compress" },
  "download-video": { title: "Download Video", icon: "download", note: "Paste a link from Instagram, Pinterest, LinkedIn or YouTube; the video goes to Downloads.", native: true },
  "studio": { title: "Browser Studio", icon: "monitor-play", note: "Record a website at a fixed size, with the clicks and keys as sounds.", native: true },
  "camera-studio": { title: "Camera Studio", icon: "camera", note: "Record yourself with a teleprompter; the takes go to Video Producer.", native: true },
  "sound-studio": { title: "Sound Studio", icon: "circle-dot", note: "Make Matter's sounds with your voice, or roll one.", native: true },
};

let toolDetached = [];
let toolBusy = [];
let toolHolding = [];
let toolStageObserver = null;
let toolRendered = null;

function postToolFrame(message) {
  try { window.webkit?.messageHandlers?.matterTool?.postMessage(message); } catch {}
}

/// Browser Studio films the window it is in: while it records here, the
/// section can't change. True (and says why) when that is the case.
function toolHoldsWall() {
  if (state.scope.kind !== "tool" || !toolHolding.includes(state.scope.id)) return false;
  showToast(`${INLINE_TOOLS[state.scope.id].title} is filming this window. Stop the recording first.`);
  return true;
}

/// Rail buttons: an inline tool becomes the section, any other opens its window.
function openTool(id) {
  if (!INLINE_TOOLS[id]) { api.post(`/api/tools/${id}`); return; }
  if (state.scope.kind === "tool" && state.scope.id === id) return;
  if (toolHoldsWall()) return;
  state.scope = { kind: "tool", id };
  toolRendered = null;
  renderSidebar();
  markActiveTool();
  refreshToolState().then(renderTool);
  renderTool();
}

/// Called when another section is chosen; false when the tool keeps the Wall.
function closeTool() {
  if (state.scope.kind !== "tool") return true;
  if (toolHoldsWall()) return false;
  toolStageObserver?.disconnect();
  toolStageObserver = null;
  toolRendered = null;
  postToolFrame({});
  document.getElementById("toolView").hidden = true;
  document.getElementById("toolbar").hidden = false;
  document.getElementById("content").hidden = false;
  state.scope = { kind: "none" }; // the caller sets the new section
  markActiveTool();
  refreshToolState().then(markActiveTool);
  return true;
}

/// The open tool's rail item is highlighted; one recording elsewhere gets a dot.
function markActiveTool() {
  document.querySelectorAll("#sidebar [data-tool]").forEach(b => {
    const id = b.dataset.tool;
    const on = state.scope.kind === "tool" && state.scope.id === id;
    b.classList.toggle("active", on);
    on ? b.setAttribute("aria-current", "page") : b.removeAttribute("aria-current");
    const dot = toolBusy.includes(id) && !on;
    b.querySelector(".busy-dot")?.remove();
    if (dot) {
      b.insertAdjacentHTML("beforeend", `<span class="busy-dot" aria-hidden="true"></span>`);
      b.setAttribute("aria-label", `${INLINE_TOOLS[id]?.title || b.title}, recording`);
    } else b.removeAttribute("aria-label");
  });
}

async function refreshToolState() {
  const s = await api.get("/api/tools/state").catch(() => null);
  toolDetached = s?.detached || [];
  toolBusy = s?.busy || [];
  toolHolding = s?.holding || [];
}

// The app calls this when a tool's own window opens or closes.
window.matterToolsChanged = async () => {
  await refreshToolState();
  markActiveTool();
  if (state.scope.kind === "tool") renderTool();
};

/// Draws the section; the poll calls it too, so it only rebuilds on change.
function renderTool() {
  const id = state.scope.id, tool = INLINE_TOOLS[id];
  const view = document.getElementById("toolView");
  document.getElementById("toolbar").hidden = true;
  document.getElementById("content").hidden = true;
  document.getElementById("zoomPill").hidden = true;
  view.hidden = false;
  const detached = toolDetached.includes(id);
  const holding = toolHolding.includes(id);
  const signature = `${id}|${detached}|${holding}`;
  if (toolRendered === signature) return;
  toolRendered = signature;
  toolStageObserver?.disconnect();
  toolStageObserver = null;

  const head = `<header class="tool-head">
      <span class="tool-head-icon" aria-hidden="true">${icon(tool.icon)}</span>
      <div class="tool-head-text"><h1 class="tool-head-title">${tool.title}</h1><div class="tool-head-note">${tool.note}</div></div>
      <div class="spacer"></div>
      ${detached || holding ? "" : `<button class="pill" data-tool-act="window">${icon("app-window")} Open in window</button>`}
    </header>`;
  const stage = detached
    ? `<div class="tool-stage tool-stage--center"><div class="tool-empty">
        <div class="tool-empty-title">${tool.title} is in its own window</div>
        <div>It keeps working there. Close that window and it comes back here.</div>
        <div class="tool-empty-actions"><button class="pill pill--invert" data-tool-act="show">${icon("app-window")} Show the window</button></div></div></div>`
    : tool.url ? `<div class="tool-stage"><iframe src="${tool.url}" title="${tool.title}"></iframe></div>`
    : `<div class="tool-stage" id="toolStage"></div>`;
  view.innerHTML = head + stage;
  view.querySelectorAll("[data-tool-act]").forEach(b => b.addEventListener("click", () => {
    b.blur();
    api.post(`/api/tools/${id}`); // opens (or brings forward) its window
  }));

  const frame = view.querySelector("iframe");
  if (frame) {
    // The page's own Matter title would repeat the head above it.
    frame.addEventListener("load", () => {
      try { frame.contentDocument.head.insertAdjacentHTML("beforeend", `<style>#toolbar .brand { display: none; }</style>`); } catch {}
    });
  }
  // Detached still names the tool: closing its window brings it back here.
  if (detached || !tool.native) { postToolFrame(detached ? { tool: id, detached: true } : { tool: id, web: true }); return; }
  const stageEl = view.querySelector("#toolStage");
  const send = () => {
    const r = stageEl.getBoundingClientRect();
    postToolFrame({ tool: id, x: r.left, y: r.top, width: r.width, height: r.height, viewportHeight: window.innerHeight });
  };
  toolStageObserver = new ResizeObserver(send);
  toolStageObserver.observe(stageEl);
  send();
}
