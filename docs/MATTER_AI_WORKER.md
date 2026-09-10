# Matter — Local AI Annotation Worker

Status: **MLX wired in and compiling; only the model download + a verified
inference run remain.**

Done: `mlx-swift-examples` 2.29.1 (`MLXVLM`, `MLXLMCommon`) added to the Matter
target; Metal Toolchain component installed; `MACOSX_DEPLOYMENT_TARGET` 13.0 →
14.0 (MLX requires macOS 14); `MLXVLMEngine.generate(_:)` implemented against
the `perform { … MLXLMCommon.generate … }` API. `#if canImport(MLXVLM)` is now
true, so `AIModelManager.makeEngine()` returns the real engine — but only once
a model is on disk. Until then, still OCR-only.

Remaining: **download the model (Step 2 below)** and confirm `generate()`
returns parseable JSON on a real image.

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

## Step 4 — later: move it behind XPC

`CreativeAIAnnotationService.xpc`. The seam is `VLMEngine`: add an
`XPCVLMEngine` that forwards `generate(_:)` over an `NSXPCConnection`, and make
`AIModelManager.makeEngine()` return it instead of `MLXVLMEngine` directly. The
service target hosts `MLXVLMEngine`; nothing else in the app changes. This
needs a new target in `Matter.xcodeproj` (Sources/Frameworks/Resources phases,
an `Embed XPC Services` copy phase in the app) — do it once the in-process
backend is proven.

## Testing without the model

`VLMAnnotationContractTests`, `CompositeAssetAnnotatorTests`,
`AIModelManagerTests` all run with no model. For an end-to-end check, add a
`ScriptedVLMEngine` returning a canned JSON string and point a
`BaseLibraryStore` test annotator at it.
