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
- **The Base is a Pinterest-style visual library**: a masonry gallery with a
  sidebar of Collections (create / rename / delete, file assets in), All /
  Favorites, kind + source + text filters, and a detail sheet with ← →
  navigation. Save into it by Import, drag-drop, ⌘V, **Save URL…** (downloads
  a page's Open Graph image + keeps its provenance), History → "Send to Base",
  or automatically as you capture (toggle in the ⋯ menu).
- **No Snapzy onboarding**; rebranded to Matter (new app + menu-bar icon,
  rewritten About, the Sparkle-era update UI removed).
- **On-device AI annotation works end to end, out of process.** Apple Vision
  OCR runs in-app on every imported image; the semantic pass (title / summary /
  tags via MLX + Qwen3-VL-4B-Instruct-MLX-4bit) runs entirely inside
  `CreativeAIAnnotationService.xpc` — the app binary links neither MLX nor the
  model (§19). OCR and the VLM are independent jobs so the fast one isn't
  blocked by the ~20s model load. Without a model, annotation is OCR-only.
  See `docs/MATTER_AI_WORKER.md`.
- **App + test target build green** (`xcodebuild` Debug/arm64, macOS 14+). The
  **V1 loop — Capture → Base → AI annotation → Browse → Detail — is done**,
  with tests covering import → probe → dedup → metadata-merge → OCR → VLM
  contract/merge → live MLX inference → capture bridge → clipboard → delete.

- **In sync with upstream Snapzy v2.1.0-beta.1** (Liquid Glass, Delayed
  Capture, camera overlay, curve arrows, history pin/keyboard nav, …).
  `scripts/sync-upstream-snapzy.sh` refreshes the `upstream-renamed` branch
  for the next merge.
- **Edit any file, not just captures**: Finder → Open With → Matter (or the
  menu bar's *Edit a File…*) sends videos to the video editor (trim, cut,
  speed, zoom, export), images to the editor, PDFs to the compressor. The
  Base's *Edit a Copy* does the same on a copy in `<export folder>/Matter Edits`.
- **Compress PDF…**: six levels (lossless qpdf → greyscale 72 dpi Ghostscript)
  computed in parallel with real sizes and previews; needs
  `brew install ghostscript qpdf`.
- Purple square icon, so a running Matter is never mistaken for Snapzy.

Next:

1. Editor / composition work (§12–16).
2. Tidy-up: unreferenced L10n cloud strings, the `AppUpdater` shim + "Check for
   Updates" UI, the pre-existing Swift-6 warnings in `Features/History`.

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
