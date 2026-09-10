# Matter — Local AI Annotation Worker

Status: **done, running out of process.**

Every imported image gets deterministic Apple Vision OCR **in the app**. The
semantic pass — title / summary / tags / categories from a local
vision-language model (§4, §5, §19) — runs entirely inside
`CreativeAIAnnotationService.xpc`. The Matter app binary links neither MLX nor
the model.

Verified by `XPCVLMEngineLiveTests`: app → `NSXPCConnection` → service → MLX →
Qwen3-VL-4B → parseable structured JSON, ~13–20 s (skips itself when no model
is installed).

## Shape

```
BaseLibraryStore
  └─ annotators: [VisionOCRAssetAnnotator,               // in-app, ~0.2s
                  VLMAssetAnnotator(engine: XPCVLMEngine)]  // out-of-process, ~20s
        run as independent Tasks; each result merged into the AI row as it lands

XPCVLMEngine  ──NSXPCConnection(creativeAIAnnotationServiceName)──▶  CreativeAIAnnotationService.xpc
  (app side)                                                          ServiceDelegate
                                                                     AnnotationService  (protocol impl, idle-unload 120s)
                                                                     VLMRunner          (MLX: load model, generate)
```

`CreativeAIAnnotationProtocol.swift` (the `@objc` contract — one
string-in/string-out call plus `unloadModel`) is compiled into both targets.
`AIModelManager.makeEngine()` returns `XPCVLMEngine` only when the model is on
disk and "image understanding" is enabled, else `UnavailableVLMEngine`
(OCR-only).

## Files

| Piece | File |
| --- | --- |
| Annotator boundary | `Matter/Features/Base/AI/AssetAIAnnotator.swift` |
| JSON contract + prompt + tolerant parser | `…/AI/VLMAnnotationContract.swift` |
| Engine seam | `…/AI/VLMEngine.swift` (`VLMEngine`, `UnavailableVLMEngine`) |
| VLM annotator + composite | `…/AI/VLMAssetAnnotator.swift` |
| Model presence / lifecycle | `…/AI/AIModelManager.swift` |
| XPC contract (shared) | `…/AI/CreativeAIAnnotationProtocol.swift` |
| App-side engine | `…/AI/XPCVLMEngine.swift` |
| The service | `MatterAIService/{main,ServiceDelegate,AnnotationService,VLMRunner}.swift` + `Info.plist` |

Unit-tested with no model: `VLMAnnotationContractTests` (prose/fence-wrapped
JSON, braces-in-strings, sanitisation), `CompositeAssetAnnotatorTests`,
`AIModelManagerTests`.

## How it was assembled

1. **MLX packages** — `mlx-swift-examples` @ `2.29.1` (products `MLXVLM`,
   `MLXLMCommon`) is a package reference in `Matter.xcodeproj`; the products
   are on the **MatterAIService** target only. Pulls in `mlx-swift`,
   `swift-transformers`, `swift-jinja`, `GzipSwift`, `swift-numerics`,
   `swift-collections`.
2. **Metal Toolchain** — `xcodebuild -downloadComponent MetalToolchain`
   (~690 MB); MLX compiles Metal shaders at build time.
3. **Deployment target** — bumped 13.0 → **14.0** (MLX is `.macOS(.v14)`).
4. **The XPC target** was added with the `xcodeproj` Ruby gem
   (`gem install --user-install xcodeproj`) — see
   `scratch/add_xpc_target.rb`-style script: new `PBXNativeTarget`
   (`com.apple.product-type.xpc-service`), a `PBXFileSystemSynchronizedRootGroup`
   for `MatterAIService/`, the two MLX package products moved off the app onto
   it, a Copy Files phase on the app embedding `MatterAIService.xpc` into
   `Contents/XPCServices/`, and a target dependency.
5. **The model** goes to
   `~/Library/Application Support/Matter/Models/Qwen3-VL-4B-Instruct-MLX-4bit/`
   (this machine only — not in the repo). Ready when it holds `config.json` +
   a `*.safetensors`. Nothing downloads it automatically (§21); the in-app
   `BaseAIStatusPill` shows the `huggingface-cli` command.

## Remaining knobs (optional)

- Tune the prompt / `768×768` resize / sampling once you have looked at real
  replies for your own images.
- Harden: add an `_AllowedClients` code-signing requirement to the service's
  `Info.plist` once the app is signed.
