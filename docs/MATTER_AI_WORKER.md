# Matter — Local AI Annotation Worker

Status: **architecture in place, model backend not yet wired.**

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
| Real MLX backend | `…/AI/MLXVLMEngine.swift` — `#if canImport(MLXVLM)` | ⛔ stub `generate()` |
| Wiring | `BaseLibraryStore.defaultAnnotator()` = `Composite([VisionOCR, VLM])` | ✅ (VLM engine resolves to `Unavailable` until below is done) |

Nothing downloads a model on its own (§21). With no model present the Base is
fully usable with OCR-only annotation.

## Step 1 — add the MLX packages to `Matter.xcodeproj`

In Xcode: **File → Add Package Dependencies…**

```
https://github.com/ml-explore/mlx-swift-examples   (pin an exact tag)
```

Add these products to the **Matter** app target: `MLXVLM`, `MLXLMCommon`
(they pull in `mlx-swift`). This makes `#if canImport(MLXVLM)` true, so
`MLXVLMEngine.swift` starts compiling.

Entitlements: MLX uses Metal; the app is not sandboxed post-`SandboxOff`
migration, so no extra entitlement is required for local file + GPU access.

## Step 2 — get the model onto disk

`AIModelManager.shared.modelDirectory` →
`~/Library/Application Support/Matter/Models/Qwen3-VL-4B-Instruct-MLX-4bit/`

```
huggingface-cli download lmstudio-community/Qwen3-VL-4B-Instruct-MLX-4bit \
  --local-dir "~/Library/Application Support/Matter/Models/Qwen3-VL-4B-Instruct-MLX-4bit"
```

The manager treats the dir as ready when it contains `config.json` and at least
one `*.safetensors`. (`installationInstructions` shows this in-app.)

## Step 3 — implement `MLXVLMEngine.generate(_:)`

The stub loads a `ModelContainer` from `modelDirectory` and throws. Fill in the
body against the pinned `mlx-swift-examples` API — roughly:

```swift
let container = try await loadedContainer()
return try await container.perform { context in
    let input = try await context.processor.prepare(
        input: .init(
            messages: [
                ["role": "system", "content": prompt.system],
                ["role": "user", "content": prompt.user],
            ],
            images: [.url(prompt.imageURL)]
        )
    )
    var text = ""
    let stream = try MLXLMCommon.generate(
        input: input, parameters: .init(temperature: 0.2), context: context
    )
    for await item in stream {
        if let chunk = item.chunk { text += chunk }
    }
    return text
}
```

`VLMAnnotationContract.parse` already tolerates fences / prose around the JSON.

Keep the actor's `unload()` wired to an idle timer so the model does not stay
resident (§19: "AI worker can become idle/terminate").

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
