# Matter — Local AI Annotation Worker

Status: **done — running out of process.** Deterministic Vision OCR runs
in-app on every imported image; the semantic pass (title / summary / tags)
runs entirely inside `CreativeAIAnnotationService.xpc` (§19). The Matter app
binary links neither MLX nor the model. Verified by `XPCVLMEngineLiveTests`
(app → NSXPCConnection → service → MLX → Qwen3-VL → parseable JSON, ~13-20s).

Nothing on the roadmap for the worker itself. The remaining knobs are tuning
(prompt / resize / sampling once you see real replies) and hardening
(`_AllowedClients` code-signing requirement on the service).

Done:
- `mlx-swift-examples` 2.29.1 (`MLXVLM`, `MLXLMCommon`) on the Matter target;
  Metal Toolchain component installed; `MACOSX_DEPLOYMENT_TARGET` 13.0 → 14.0.
- `MLXVLMEngine.generate(_:)` implemented and live-verified.
- Model downloaded to `~/Library/Application Support/Matter/Models/Qwen3-VL-4B-Instruct-MLX-4bit/`
  (this machine only — not in the repo; other machines get the in-app install
  instructions and run OCR-only until a model is placed there).
- `BaseLibraryStore` runs OCR and the VLM as independent jobs so the fast one
  is never blocked by the ~20s model load.

Deterministic Apple Vision OCR already runs on every imported image
(`VisionOCRAssetAnnotator`). This document is the finish line for the semantic
half — title / summary / tags / categories from a local vision-language model
(§4, §5, §19 of `Workstation/Personal_Creative_Workstation_Project_Prompt_v2.md`).

## What already exists

| Piece | File | Done |
| --- | --- | --- |
| Annotator boundary | `Matter/Features/Base/AI/AssetAIAnnotator.swift` | ✅ |
| Structured JSON contract + prompt + parser | `…/AI/VLMAnnotationContract.swift` | ✅ (unit-tested: prose-wrapped JSON, braces-in-strings, sanitisation limits) |
| Engine seam | `…/AI/VLMEngine.swift` (`VLMEngine`, `UnavailableVLMEngine`) | ✅ |
| Annotator using the engine | `…/AI/VLMAssetAnnotator.swift` (`VLMAssetAnnotator`, `CompositeAssetAnnotator`) | ✅ (unit-tested merge + fail-isolation) |
| Model presence / lifecycle manager | `…/AI/AIModelManager.swift` | ✅ (state machine unit-tested) |
| Real MLX backend | `…/AI/MLXVLMEngine.swift` — `#if canImport(MLXVLM)` | ✅ implemented (unverified without a model) |
| Wiring | `BaseLibraryStore.defaultAnnotator()` = `Composite([VisionOCR, VLM])` | ✅ (VLM engine resolves to `Unavailable` until a model is on disk) |

Nothing downloads a model on its own (§21). With no model present the Base is
fully usable with OCR-only annotation.

## Step 1 — MLX packages (DONE)

`mlx-swift-examples` @ `2.29.1` is a package reference in
`Matter.xcodeproj/project.pbxproj`; products `MLXVLM` + `MLXLMCommon` are on
the **Matter** target. This pulled in `mlx-swift`, `swift-transformers`,
`swift-jinja`, `GzipSwift`, `swift-numerics`, `swift-collections`.

Two things this required (also done):
- **Metal Toolchain**: `xcodebuild -downloadComponent MetalToolchain` (~690 MB)
  — MLX compiles Metal shaders at build time.
- **Deployment target** bumped 13.0 → **14.0** (MLX `Package.swift` is
  `.macOS(.v14)`). Personal tool on Apple Silicon, so fine.

Entitlements: the app is unsandboxed post-`SandboxOff` migration, so no extra
entitlement is needed for local file + GPU access.

## Step 2 — get the model onto disk

`AIModelManager.shared.modelDirectory` →
`~/Library/Application Support/Matter/Models/Qwen3-VL-4B-Instruct-MLX-4bit/`

```
huggingface-cli download lmstudio-community/Qwen3-VL-4B-Instruct-MLX-4bit \
  --local-dir "~/Library/Application Support/Matter/Models/Qwen3-VL-4B-Instruct-MLX-4bit"
```

The manager treats the dir as ready when it contains `config.json` and at least
one `*.safetensors`. (`installationInstructions` shows this in-app.)

## Step 3 — `MLXVLMEngine.generate(_:)` (DONE — needs a real-model check)

Implemented against `mlx-swift-examples` 2.29.1:
`VLMModelFactory.shared.loadContainer(configuration: .init(directory:))` →
`container.perform { context in … context.processor.prepare(input: UserInput(chat:))
… MLXLMCommon.generate(input:parameters:context:) … }`, collecting `item.chunk`.
Near-greedy sampling (`temperature 0.2`), image passed as `.ciImage`, reply
capped at 4 000 chars. `VLMAnnotationContract.parse` strips any fences/prose.

Still to verify once a model is installed: that Qwen3-VL-4B actually returns a
JSON object for a Base image, and tune the resize (`768×768`) / prompt if not.
`unload()` clears the container + GPU cache; wire it to an idle timer in
`AIModelManager` so the model doesn't stay resident (§19).

## Step 4 — behind XPC (DONE)

`MatterAIService` target (added with the `xcodeproj` Ruby gem — synchronized
source folder, its own `MLXVLM`/`MLXLMCommon` package products, embedded into
the app at `Contents/XPCServices/` via a Copy Files phase + target
dependency). Bundle id `com.omarmootamri.matter.MatterAIService` — matches
`creativeAIAnnotationServiceName`.

- `MatterAIService/`: `main.swift`, `ServiceDelegate`, `AnnotationService`
  (implements `CreativeAIAnnotationProtocol`, debounced idle-unload after
  120s), `VLMRunner` (the MLX call).
- App side: `CreativeAIAnnotationProtocol.swift` (shared, compiled into both
  targets), `XPCVLMEngine` (opens the connection, forwards `generate`).
  `MLXVLMEngine.swift` is deleted — the app no longer imports MLX.
- Deployment target stays macOS 14 (only the service needs it now).

## Testing without the model

`VLMAnnotationContractTests`, `CompositeAssetAnnotatorTests`,
`AIModelManagerTests` all run with no model. For an end-to-end check, add a
`ScriptedVLMEngine` returning a canned JSON string and point a
`BaseLibraryStore` test annotator at it.
