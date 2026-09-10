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
- Scaffolded the **Base** module (`Matter/Features/Base/`): the Asset model, the
  three-tier system / AI / user metadata split, the Base SQLite schema, the
  library store, and the deterministic import pipeline.

In progress (see `docs/MATTER_ARCHITECTURE.md` → "Build order"):

1. Finish cloud/Sparkle cleanup so the app builds green.
2. Wire the Base store + ingest pipeline end to end, with tests.
3. Base gallery + asset detail UI off the menu bar.
4. Deterministic Vision OCR on import; AI annotator boundary (`NoopAIAnnotator` for now).
5. Then the on-device AI worker (`CreativeAIAnnotationService.xpc`, Qwen3-VL-4B-MLX),
   then capture / editor / composition work.

## Design

- **`Workstation/Personal_Creative_Workstation_Project_Prompt_v2.md`** — the product brief.
- **`docs/MATTER_ARCHITECTURE.md`** — the V1 foundation proposal: Asset model,
  schema, filesystem layout, metadata ownership, service layer, import pipeline,
  and the Snapzy → Matter reuse/refactor/replace map.
- `docs/` also carries Snapzy's original architecture notes (renamed), still broadly accurate.

## Build

Xcode 26+, Apple Silicon. Open `Matter.xcodeproj`, scheme `Matter`.
(The project won't build green until the cloud/Sparkle cleanup lands — step 1 above.)

## Credit

Built on the substantial native-macOS infrastructure of **Snapzy** by Trong Duong Duc.
