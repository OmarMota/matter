# Matter — Architecture Proposal (V1 Foundation)

> Response to **§28 First Task** of `Workstation/Personal_Creative_Workstation_Project_Prompt_v2.md`.
> Written after inspecting the Snapzy codebase (470 Swift files, ~150k LOC) that this repo is forked from.

---

## Step 1 — What Snapzy already gives us

Snapzy is a mature, well-factored SwiftUI + AppKit **menu-bar app**. Relevant subsystems, as found:

| Area | Where | Notes for Matter |
| --- | --- | --- |
| App shell | `Matter/App/` — `MatterApp` (`@main`), `AppDelegate`, `AppCoordinator`, `AppEnvironment`, `AppStatusBarController` | Menu-bar lifecycle, deep-link routing, window coordination. **Reuse as-is.** |
| Persistence | `Matter/Services/Persistence/DatabaseManager.swift` (was `Services/Cloud/`) | GRDB `DatabasePool`, `DatabaseMigrator`, DB at `~/Library/Application Support/Matter/matter.db`. `eraseDatabaseOnSchemaChange` in DEBUG. **Reuse the pattern; Base gets its own pool (see below).** |
| Capture history | `Matter/Services/History/` — `CaptureHistoryRecord` (GRDB), `CaptureHistoryStore` (`@MainActor ObservableObject`, `ValueObservation` → `@Published records`), `HistoryThumbnailGenerator`, `CaptureHistoryRetentionService` | This is the closest existing thing to "Base", but it is an **ephemeral capture log**, not a curated library. Matter keeps it and *bridges* records into the Base. **Template for `BaseLibraryStore`.** |
| Screen capture | `Matter/Services/Capture/` + `Matter/Features/Capture/` — `ScreenCaptureManager`, `ScreenRecordingManager`, ScreenCaptureKit sessions, area selection, scrolling capture, smart-element capture | **Reuse.** Feeds the Base via a capture→asset bridge in V2+. |
| Recording metadata | `Matter/Services/Capture/RecordingMetadata.swift` — versioned (v5) sidecar JSON: `captureSize`, `samplesPerSecond`, `mouseSamples: [RecordedMouseSample]` (`time`, `normalizedX/Y`, `isInsideCapture`), audio track roles. Stored in `Captures/RecordingMetadata/` keyed by security-scoped bookmark + `index.json`. `RecordingMouseTracker` polls `NSEvent.mouseLocation` at 60–120 Hz. | **Reuse.** **Gap:** no click events recorded — extend `RecordedMouseSample` / add `RecordedInputEvent` for click-driven auto-zoom (V2, §12). |
| Video editor | `Matter/Features/VideoEditor/` — separate window (`VideoEditorWindowController`), `ZoomSegment` model (start/duration/level 1–4×/normalized center/`auto`\|`manual`/followSpeed), `ZoomCalculator` (easing/interpolation), `VideoEditorAutoFocusEngine` (camera path from mouse samples), `VideoEditorExporter` + `ZoomCompositor`, `SpeedSegment`, GIF settings/export | **Reuse & extend.** Non-destructive already (segments are timeline data, not baked). Composition canvas (§13) and motion system (§16) are new panels on top. |
| Export | `Matter/Features/VideoEditor/Services/VideoEditorExporter.swift`, `GIFConverter`, `GIFResizer`, `Services/Media/GIFConverter.swift` | AVFoundation/VideoToolbox based. **Reuse; formalize as the `Renderer` subsystem** (§14) — pull it behind a UI-independent interface. |
| Quick Access | `Matter/Features/QuickAccess/` — floating panel, `QuickAccessScreenAnchor`, `QuickAccessPosition`, per-display placement | Already does "follow the active display" (§17). **Reuse.** |
| OCR | `Matter/Services/Media/OCR/` — `VisionOCRProvider`, profiles, link/QR detection | Apple Vision, on-device. **Reuse for deterministic OCR** (§5). The remote OCR provider is dead code now — delete during the cloud-cleanup pass. |
| Deterministic media facts | `ImageIO`, `AVAsset`, Vision already in use across the app | Covers dimensions/duration/frame-rate/OCR/QR (§5). Add SHA-256 + perceptual hash + palette. |
| Clipboard | `Matter/Services/Clipboard/ClipboardHelper.swift` | **Reuse** for clipboard import. |
| Diagnostics | `Matter/Services/Diagnostics/DiagnosticLogger.swift` | **Local only** — daily `.txt` in `~/Library/Logs/Matter/`. Not telemetry. **Keep.** Remote problem-report upload (`Features/CrashReport`) already removed. |

### Removed already (this repo, commits 2–3)
`Services/Cloud` (Cloudflare R2 upload), `Services/Updates` + `Features/Updates` (Sparkle), `Features/CrashReport`, and release/distribution tooling (Homebrew cask, appcast, DMG/notarization scripts, localized marketing READMEs).
Still pending: Sparkle package/link in `project.pbxproj`, and ~29 `CloudUpload*` UI/deep-link call sites + 3 `CrashReport` refs to stub or delete. Tracked in **Step 5**.

---

## Step 2 — The Asset / Base foundation

### 2.1 Two databases, on purpose

| DB | Location | Owns | Lifecycle |
| --- | --- | --- | --- |
| **App DB** (existing) | `~/Library/Application Support/Matter/matter.db` | capture history, preferences that need SQL, app-internal state | tied to the app install |
| **Base DB** (new) | `<BaseRoot>/Database/library.sqlite` | the curated library: assets + all their metadata, tags, collections | **travels with the Base folder** — user picks where `<BaseRoot>` lives (§8) |

The Base is portable: point Matter at a folder on an external drive, sync it with your own tool, or move it — the media and its `library.sqlite` stay together. The App DB never leaves App Support.

`BaseLibraryStore` owns a second GRDB `DatabasePool`, created the same way `DatabaseManager` creates the first, but rooted at the user-chosen Base location and with its own `DatabaseMigrator`.

### 2.2 Filesystem layout (§8)

```
<BaseRoot>/                       default: ~/Matter/Base   (user-relocatable, security-scoped bookmark)
├── Assets/                       canonical image originals        <assetID>.<ext>
├── Recordings/                   canonical video / gif originals  <assetID>.<ext>
├── Imports/                      staging area for in-flight imports (cleared on success)
├── Exports/                      renderer output — derivatives, never sources
├── Thumbnails/                   <assetID>.heic   (single 512pt thumb in V1)
└── Database/
    └── library.sqlite           + -wal / -shm
```

Rules:
- **Every asset has a stable internal ID** (`asset_<ULID>`, Crockford base32, sortable by creation time). Generated by us — no dependency.
- **Canonical filename = `<assetID>.<originalExtension>`.** AI-suggested titles are display metadata only and can change freely without touching the file.
- Media is **copied** into the Base on import (originals outside the Base are never mutated or moved). `byteSize` + `fileHashSHA256` recorded so duplicate detection (§9, V3) is a pure lookup.
- Paths stored in SQLite are **relative to `<BaseRoot>`**, so moving the Base doesn't invalidate rows.

### 2.3 Metadata ownership — three tables, never merged in storage (§6)

Storage keeps the three categories physically separate so AI regeneration can never clobber user edits. The UI reads a computed `AssetDetail` that merges them.

**`asset`** — system-owned, one row per asset:

| column | type | notes |
| --- | --- | --- |
| `id` | TEXT PK | `asset_<ULID>` |
| `kind` | TEXT | `image` \| `video` \| `gif` |
| `storedRelativePath` | TEXT | e.g. `Assets/asset_….png` |
| `originalFileName` | TEXT | as imported |
| `fileHashSHA256` | TEXT | full-content hash |
| `perceptualHash` | TEXT? | pHash for near-dup (V3) |
| `byteSize` | INTEGER | |
| `pixelWidth`, `pixelHeight` | INTEGER? | |
| `durationSeconds` | DOUBLE? | video/gif |
| `frameRate` | DOUBLE? | video/gif |
| `dominantColorsJSON` | TEXT? | deterministic palette `["#rrggbb", …]` |
| `thumbnailRelativePath` | TEXT? | `Thumbnails/asset_….heic` |
| `sourceKind` | TEXT | `screenshot`\|`recording`\|`clipboard`\|`file`\|`url` |
| `sourceURLString`, `sourceDomain`, `sourceTitle`, `sourceAuthor` | TEXT? | **provenance, kept apart from AI metadata** (§9) |
| `sourcePublishedAt` | DATETIME? | |
| `originalCreatedAt` | DATETIME? | source file ctime when known |
| `importedAt`, `updatedAt` | DATETIME | |
| `deletedAt` | DATETIME? | soft-delete tombstone (hard delete also offered) |

Indexes: `kind`, `importedAt`, `fileHashSHA256`, `deletedAt`.

**`assetAIMetadata`** — AI-owned, 0..1 per asset, PK = `assetID`:

`title`, `summary`, `visualDescription`, `ocrText` (AI-interpreted; raw Vision OCR also cached here as `ocrRawText`), `tagsJSON`, `visualCategoriesJSON`, `detectedSubject`, `designStyle`, `usefulnessNote` — all nullable — plus `modelIdentifier`, `schemaVersion` (INTEGER), `status` (`pending`\|`running`\|`succeeded`\|`failed`\|`skipped`), `generatedAt`, `errorMessage`.
Regenerating AI = delete + reinsert this row. Nothing else is touched.

**`assetUserMetadata`** — user-owned, 0..1 per asset, PK = `assetID`:

`customTitle`, `notes`, `whySaved`, `manualTagsJSON`, `removedAITagsJSON` (tags the user rejected — so a re-run doesn't resurrect them), `rating` (INTEGER 0–5?), `isFavorite` (BOOL), `isArchived` (BOOL), `createdAt`, `updatedAt`.
Only ever written in response to a direct user action.

**`assetTag`** — flattened search index, derived: `(assetID TEXT, tag TEXT, origin TEXT)` where `origin ∈ {ai, user}`, unique on `(assetID, tag)`. Rebuilt from the JSON columns on any metadata write. Gives fast tag filtering without semantic search (§11 V1).

**`collection`** `(id TEXT PK, name TEXT, createdAt DATETIME)` and **`collectionMember`** `(collectionID TEXT, assetID TEXT, position INTEGER)`.

### 2.4 The merged read model (not persisted)

```
AssetDetail.effectiveTitle  = user.customTitle ?? ai.title ?? asset.originalFileName
AssetDetail.effectiveTags   = user.manualTags ∪ (ai.tags \ user.removedAITags)
AssetDetail.summary         = ai.summary            (never user-authored; user writes notes)
AssetDetail.provenance      = asset.source*         (always from system columns)
```

`AssetListItem` is the lightweight projection the gallery observes (id, kind, thumbnailRelativePath, effectiveTitle, isFavorite, isArchived, importedAt).

### 2.5 Thumbnail strategy

- One 512-pt (`@2x` → 1024px) thumbnail per asset, `HEIC` q≈0.7, at `Thumbnails/<assetID>.heic`.
- Generated **off the main actor** by `AssetThumbnailService` (a worker queue mirroring `HistoryThumbnailGenerator`): `QLThumbnailGenerator` for images, `AVAssetImageGenerator` (frame at 10%) for video/gif.
- Missing/stale thumbnail is non-fatal — the gallery falls back to a kind-based placeholder and the asset row still renders.
- Regeneration is idempotent and keyed by `assetID`; deleting an asset deletes its thumbnail.

### 2.6 Base service layer

```
BaseLocation                resolve/create <BaseRoot> tree; persist user choice as
                            security-scoped bookmark (UserDefaults key matterBaseBookmark);
                            subdirectory(_:) accessor; default ~/Matter/Base
BaseDatabase                opens the DatabasePool at Database/library.sqlite; owns the
                            Base DatabaseMigrator (mirrors DatabaseManager)
BaseLibraryStore            @MainActor ObservableObject. ValueObservation →
  (ObservableObject)          @Published private(set) var items: [AssetListItem]
                            API: importAssets(_:), assetDetail(id:), setUserMetadata(id:_:),
                            applyAIMetadata(id:_:), setFavorite/​setArchived, delete(id:hard:),
                            collections CRUD
AssetIngestPipeline         stage → probe (deterministic facts) → adopt into canonical dir →
                            insert asset row → enqueue thumbnail job → enqueue AI job
AssetProbe                  UTType/kind, pixel size (ImageIO), duration/fps (AVAsset),
                            SHA-256, byteSize, dominant colors  — NO LLM (§5)
AssetImporter (protocol)    canHandle(_:) / stage(_:) async throws -> StagedAsset
  ├─ FileAssetImporter        PNG JPG HEIC WebP GIF MP4 MOV from disk
  ├─ ClipboardAssetImporter   NSPasteboard image or file URL
  └─ CaptureBridgeImporter    adopt a temp capture / CaptureHistoryRecord into the Base
AssetThumbnailService       off-main worker; QLThumbnailGenerator / AVAssetImageGenerator
AssetAIAnnotator (protocol) enqueue(assetID:) — V1 ships a NoopAIAnnotator; the real
                            implementation talks to CreativeAIAnnotationService.xpc (§4, §19)
```

`CaptureHistoryStore` is left intact. A capture still lands in history; `CaptureBridgeImporter` is how it (or an imported file) becomes a first-class Base asset. Later, capture can import into the Base directly.

### 2.7 Import pipeline (§9)

```
AssetImportRequest ─▶ pick AssetImporter.canHandle ─▶ stage() into Imports/
        │
        ▼
AssetProbe: kind, dimensions, duration, fps, SHA-256, byteSize, palette   (deterministic)
        │
        ▼
dedupe check (fileHashSHA256)  ──found──▶ return existing asset, discard staged copy
        │ not found
        ▼
move Imports/<tmp> ─▶ Assets|Recordings/<assetID>.<ext>
        │
        ▼
INSERT asset row  (+ provenance columns from the request)
        │
        ├─▶ AssetThumbnailService.enqueue(assetID)
        └─▶ AssetAIAnnotator.enqueue(assetID)          [V1: no-op]
        │
        ▼
ValueObservation fires ─▶ BaseLibraryStore.items updates ─▶ gallery shows the asset
```

Every step after "move into canonical dir" is best-effort and asynchronous: a failed thumbnail or AI job never blocks the asset from appearing (§20, §25). Importing 20 files enqueues 20 independent jobs on a bounded queue.

---

## Step 2 (cont.) — Architectural map

```
                 ┌──────────────────────── Existing Snapzy ────────────────────────┐
                 │ App shell · ScreenCaptureKit capture · recording + mouse        │
                 │ metadata · video editor (zoom/speed/export) · GIF · Quick       │
                 │ Access · Vision OCR/QR · GRDB persistence · Diagnostics(local)  │
                 └────────────────────────────────────────────────────────────────┘
   REUSABLE (keep, call from new code)      REFACTOR (reshape, keep the engine)
   ───────────────────────────────────      ────────────────────────────────────
   • DatabaseManager / GRDB pattern         • VideoEditorExporter + GIFConverter
   • CaptureHistoryStore  (→ template)        → pull behind a UI-independent
   • ScreenCaptureKit capture/recording        `Renderer` interface (§14)
   • RecordingMetadata + RecordingMouse-    • VideoEditor window → add Composition
     Tracker                                   canvas (§13) + Motion (§16) panels
   • ZoomSegment / ZoomCalculator /         • RecordedMouseSample → add click /
     AutoFocusEngine                           input events for auto-zoom (§12)
   • VisionOCRProvider (deterministic OCR)  • Onboarding → trim to Matter's flow
   • QuickAccess multi-display placement    • CaptureHistory → gains a "Send to
   • ClipboardHelper                           Base" bridge
   • DiagnosticLogger (local .txt only)

   REPLACE / DELETE                          NEW MODULES (this project)
   ───────────────────────────────────      ────────────────────────────────────
   ✗ Services/Cloud (R2 upload)      done   + Base/  — BaseLocation, BaseDatabase,
   ✗ Services/Updates + Sparkle      partial   BaseLibraryStore, Asset* models,
   ✗ Features/Updates               done       AssetIngestPipeline, AssetProbe,
   ✗ Features/CrashReport (remote)   done       AssetImporter(+3), AssetThumbnailService
   ✗ Remote OCR provider            todo    + Base gallery UI (masonry) + detail view
   ✗ Cloud deep links / menu items  todo    + AI XPC boundary: AssetAIAnnotator +
   ✗ appcast / cask / DMG tooling    done       CreativeAIAnnotationService.xpc (§4)
                                             + Renderer subsystem (formalized, §14)
                                             + Composition canvas / Scenes / Motion (§13,15,16)
```

---

## Step 3 — Smallest V1

**Goal:** `Capture → Base → AI annotation → Browse → Detail` (§23 V1, §28 Step 3).
Cut to the minimum that is genuinely useful and stable:

**In V1**
1. `BaseLocation` + `BaseDatabase` + migration (tables from §2.3).
2. `BaseLibraryStore` with `ValueObservation`.
3. `AssetProbe` (deterministic facts) + `AssetIngestPipeline`.
4. Importers: **File** + **Clipboard** + **CaptureBridge** (screenshot/recording adoption).
5. `AssetThumbnailService`.
6. **Base gallery**: masonry grid window off the menu bar, favorite/archive toggles, kind filter, text search over `originalFileName` + `assetAIMetadata` + `assetUserMetadata` + `sourceDomain` + `assetTag` (§11 V1 — string search only).
7. **Asset detail view**: large preview, effective title, AI summary, tags, notes, "why I saved it", source info, palette, OCR text, dimensions/duration/dates; actions: edit metadata, open original, reveal in Finder, copy, delete/archive (§10).
8. `AssetUserMetadata` editing (the merge rules of §2.4 enforced).
9. Deterministic **OCR** via `VisionOCRProvider` on image import → `assetAIMetadata.ocrRawText`.
10. `AssetAIAnnotator` **protocol + `NoopAIAnnotator`**. The XPC service and MLX model land in the **next** phase (§28 Step 5) — the boundary exists in V1 so nothing else has to change when it arrives.

**Explicitly NOT in V1**
Screen-capture *new* UI (reuse Snapzy's as-is), video editor changes, composition canvas, webcam/scenes, motion system, URL ingestion, semantic/visual search, duplicate detection UI, the real MLX AI worker.

**Definition of done for V1** (§27): builds and runs on Apple Silicon; capture or drag-in a file → it appears in the Base with a thumbnail within a second; detail view shows deterministic facts + editable user metadata; quitting and relaunching preserves everything; deleting the Base DB leaves the media files intact and re-importable.

---

## Step 4/5 — Build order

1. **(this session)** Fork in place, rename to Matter, strip cloud/update/crash modules, restore `DatabaseManager`, scaffold the `Base/` module source, write this proposal.
2. Finish the cloud/Sparkle cleanup so the app **builds green** (remove Sparkle from `project.pbxproj`; stub/delete `CloudUpload*` + `CrashReport` call sites; drop the remote OCR provider).
3. Wire `BaseDatabase` migration + `BaseLibraryStore`; unit-test the store and the merge rules against a temp Base.
4. `AssetProbe` + `AssetIngestPipeline` + `FileAssetImporter`; test ingest end to end (fixture files → rows + files on disk).
5. `AssetThumbnailService`; `ClipboardAssetImporter`; `CaptureBridgeImporter`.
6. Base gallery window + menu-bar entry; asset detail view; user-metadata editing.
7. Vision OCR on import; `NoopAIAnnotator` wired to the pipeline.
8. **V1 ships.** Then: `CreativeAIAnnotationService.xpc` + Qwen3-VL-4B-MLX (§4), then capture/editor work (§28 Step 5).

One vertical slice at a time; the app stays buildable after each (§26).
