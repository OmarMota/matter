# Matter

A **private, local-first creative workstation for macOS** — capture or save anything,
understand it on-device, keep it organised, and turn it into polished social content
without leaving the app.

> Capture everything. Understand it locally. Keep it organised. Create from it.

Matter is a personal tool, not a product. Everything is local by default: no cloud
backend, no accounts, no subscriptions, no remote inference.

## Status

Early. This repo is a fork of [Snapzy](https://github.com/duongductrong/Snapzy)
(BSD-3-Clause) — see `NOTICE` — reshaped around a personal
`Capture → Understand → Organise → Edit → Export` workflow.

Done so far:

- Forked Snapzy, renamed to Matter, removed cloud upload, Sparkle auto-update,
  remote crash reporting, and release/distribution tooling.
- Restored the SQLite/GRDB persistence layer under `Matter/Services/Persistence/`.
- Built the **Base** module (`Matter/Features/Base/`): Asset model, the
  three-tier system / AI / user metadata split, the Base SQLite schema, the
  library store, deterministic import pipeline, and real thumbnails.
- **Deleted the cloud-upload feature end to end** — config sync, per-window
  upload buttons, Quick Access action, menu / deep-link / shortcut entries.
- **Wired the Base into the app**: menu-bar "Open Base" opens a gallery window
  with import (button + drag-drop + ⌘V paste), a History "Send to Base"
  action, kind/search/archived filters, and an asset detail view with editable
  user metadata.
- **Deterministic Vision OCR** runs on every imported image and lands in the
  asset's AI row, behind the same annotator boundary the MLX worker will use.
- **App + test target build green** (`xcodebuild` Debug/arm64). The
  **V1 loop — Capture → Base → AI annotation → Browse → Detail — is done**,
  with tests covering import → probe → dedup → metadata-merge → OCR → capture
  bridge → clipboard → delete.

Next (see `docs/MATTER_ARCHITECTURE.md` → "Build order"):

1. The on-device AI worker: `CreativeAIAnnotationService.xpc` running
   Qwen3-VL-4B-Instruct-MLX-4bit, returning structured title/summary/tags,
   plugged in as `XPCAIAnnotator: AssetAIAnnotator`.
2. Then editor / composition work.
3. Tidy-up: unreferenced L10n cloud strings, the `AppUpdater` shim + "Check for
   Updates" UI.

## Design

- **`Workstation/Personal_Creative_Workstation_Project_Prompt_v2.md`** — the product brief.
- **`docs/MATTER_ARCHITECTURE.md`** — the V1 foundation proposal: Asset model,
  schema, filesystem layout, metadata ownership, service layer, import pipeline,
  and the Snapzy → Matter reuse/refactor/replace map.
- `docs/` also carries Snapzy's original architecture notes (renamed), still broadly accurate.

## Build

Xcode 26+, Apple Silicon. Open `Matter.xcodeproj`, scheme `Matter`.

From the command line:

```sh
xcodebuild -scheme Matter -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

## Credit

Built on the substantial native-macOS infrastructure of **Snapzy** by Trong Duong Duc.
