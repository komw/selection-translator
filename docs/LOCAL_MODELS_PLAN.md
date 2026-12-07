# Plan: local MLX models and the Hugging Face model catalog

**Status: local MLX MVP integrated; native end-to-end validation is pending.**
The app has explicit engine selection, a public Hugging Face catalog, verified
revision snapshots, and a private streaming helper. API settings are preserved
and local mode never falls back to the API. The offline cache and IPC are covered
by weight-free tests. No model weights are bundled or fetched by the build.

Build with `./build.sh --universal --with-local-models --self-check` in
Terminal.app on Apple Silicon with full Xcode and its Metal Toolchain. The
helper pins MLX Swift LM 3.33.0 (FoundationModels trait disabled), MLX Swift
0.33.0 and Swift Transformers 1.4.0. The Metal build could not be completed in
the development sandbox, so loading the actual Gemma revision, translating
offline, checking formatted JSON, and measuring RAM/TTFT/tokens per second are
still release gates. The source checks cited below are not a model run.

The MVP accepts public, ungated repos and retries from verified file boundaries,
not byte offsets. Private/gated auth, deleting unfinished snapshots from the UI,
notarization, and memory-pressure profiling remain follow-up work.

## Recommendation

Add two explicitly selectable modes:

1. **OpenAI API / OpenAI-compatible** — the current mechanism, still for Intel.
2. **Local MLX model** — a native engine on Apple Silicon, without an API address.

The default suggestion in the local catalog will be
`mlx-community/gemma-4-e2b-it-4bit`. The user enters `owner/repository`; the
application first checks the repository and compatibility, shows the size/license,
and only after clicking **Pobierz** (Download) does it download the model.
Downloading any repository does not mean that every model can be run — the
architecture and the format must be supported.

We do not automatically fall back from the local model to the remote API: that
could send confidential text to the network without the user's deliberate choice.

## What was verified for the designated model

The public metadata and sources were checked while preparing this plan:

- The repository exists, is public, and the HF API reports `gated: false`.
- Checked repository revision: `238767527555cb75a05732a84dff5d6ba0dd6809`.
- `architectures: [Gemma4ForConditionalGeneration]`, `model_type: gemma4`,
  nested `text_config.model_type: gemma4_text`.
- Quantization: affine 4-bit, group 64.
- Full repository payload from the metadata: **3 583 088 661 bytes**, i.e. about
  **3.58 GB / 3.34 GiB**. Just the `model.safetensors` weights: 3 550 670 554
  bytes; the tokenizer about 32 MB.
- This is a multimodal checkpoint (text/image/audio), not an ordinary text-only
  model. For translation we use only the text path.
- The current `MLXLLM/LLMModelFactory.swift` contains both `gemma4` and exactly
  this model identifier. `Models/Gemma4.swift` reads `text_config` and removes
  the vision/audio weights in the text path. **Confirmation in the sources is
  not a run test** of a specific checkpoint.
- The current manifest `mlx-swift-lm/main`: **Swift tools 6.2**, macOS **14+**,
  `mlx-swift` at `0.33.0` in the minor range. Before implementation, a specific
  compatible release/commit with Gemma 4 support must be chosen, not tracking
  `main`.

### License blocker to resolve

The [pinned conversion card](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/blob/238767527555cb75a05732a84dff5d6ba0dd6809/README.md)
declares `license: gemma`, while its [cited upstream revision](https://huggingface.co/google/gemma-4-E2B-it/blob/70af34e20bd4b7a91f0de6b22675850c43922a03/README.md)
declares `apache-2.0` and links to [Gemma 4 terms](https://ai.google.dev/gemma/docs/gemma_4_license).
The app displays the conversion declaration and links to both cards. The
metadata discrepancy is not a legal determination: confirm the applicable
terms before a public release that recommends this model. Do not bundle weights.

The download size **is not RAM usage**. We do not yet have measurements of
memory, TTFT, tokens/s or translation quality on this checkpoint. The declared
131 072 context does not mean that such a limit should be used on a laptop.

## Architecture: recommended variant

### A. Native MLX helper — recommendation

```text
Global shortcut → Clipboard/Document → TranslationServing
                                      ├─ TranslationAPI (current)
                                      └─ LocalMLXService
                                          └─ MLXEngine process (arm64)
                                               ├─ tokenizer / chat template
                                               ├─ model + Metal / MLX
                                               └─ text stream + cancel

ModelCatalog → HF metadata / downloader → cache / readiness manifest
```

A separate process protects the menu-bar application from UI blocking, engine
failure or memory pressure. Communication over a private IPC/pipe (request ID,
text fragments, state, error, cancel), without a public port and without
content logging. There must be message size limits, timing control, and
discarding of late responses.

The current `TranslationServing` interface already separates the transport from
the clipboard and supports streaming updates. `LocalMLXService` must return the
same final text / JSON segments. The existing Slack/HTML validators and mention
protection remain shared. One translation = a fresh session; we do not keep a
history of previous selections. Configuration validation must depend on the
provider: local mode does not require an OpenAI address or key. The model
repository/revision are separate fields and do not overwrite the remote model
name. The helper receives only local session data, without the OpenAI key or
unneeded environment variables of the parent process.

### System compatibility and build

- Local MLX: **Apple Silicon + the requirements of the pinned library version**;
  the current manifest points to macOS 14+. Do not promise local MLX on Intel.
- Keep the parent application Universal/macOS 13 for the API; attach the
  arm64/macOS 14+ helper as a separate component, launched only on supported
  hardware. On the remaining Macs the local option is disabled with an
  explanation.
- **Build path: `swift build`, not xcodebuild.** The xcodebuild CLI
  synthesizes a workspace from the package, but its IDE layer cannot
  materialize a scheme for mlx-swift's nested URL-based C target (the MLX C
  library whose sources include Metal); the workspace ends up with only a
  fallback scheme named after the package ("Supported platforms ... is empty",
  then "does not contain a scheme named MLXEngine") — independent of Metal
  toolchain availability and of the package contents. The MLX ecosystem builds
  via `swift build` (its CI) or the Xcode GUI; `build-helper.sh` follows the
  CI path and reads artifacts from `.build/arm64-apple-macosx/release/`.
- The helper SwiftPM package is **self-contained**: it has no path dependency
  on the app (a `..` reference cannot be materialized by xcodebuild either,
  and the package should stay buildable from any checkout). The four IPC wire
  types (`LocalEngineLimits`, `LocalEngineRequest`, `LocalEngineEvent`, plus a
  private reduced `LocalModelError`) are mirrored from
  `Sources/TranslatorCore/LocalModels.swift` (the `====HELPER-MIRROR====`
  block) into `ModelHelper/Sources/MLXEngine/EngineProtocol.swift` and
  regenerated by `build-helper.sh` before every build.
- **Local mode translates formatted documents as plain text.** The
  structured `segments` JSON protocol is an API-engine feature: small local
  models cannot reliably produce it. When the local engine is selected, a
  Slack/HTML selection is re-wrapped as its extracted plain text, translated
  with the plain prompt, and pasted as text. Structure-preserving pastes
  (Slack custom data, HTML) remain an API-only capability.
- The local model is automatically unloaded after a configurable idle period
  (Settings → Engine, `modelAutoUnloadSeconds`, default 60 s; 0 keeps it
  loaded). The helper process is then released, which returns all of the
  model's RAM to the system; the next translation reloads it from disk.
- The Swift/Metal dependencies require a separate, correct SwiftPM/Xcode graph
  and packaging of `.metallib`/resource bundles. Just appending imports to the
  current `swiftc` script is not enough.
- Pin consistent versions of MLX, MLX Swift LM, the downloader and the tokenizer.
  The HubApi 2.x and newer integrations/macros documentation is not
  interchangeable; the concrete API is to be chosen only after the spike and
  the dependency pin. Choose the minimal MLXLLM/MLXLMCommon products, without
  the unneeded FoundationModels integration and its newer system requirements;
  check the default traits of the chosen version.
- Sign the helper and the application; check distribution/notarization, the
  Metal resources, and re-launching offline after moving the `.app` to another
  computer.

### B. Python helper (`mlx-lm` / `mlx-vlm`)

It may speed up experiments with a model whose card shows `mlx-vlm`, but the
version for users would require bundling Python, libraries and runtime updates.
More dependencies and signing/size problems. Suitable for a one-off benchmark,
not the first choice for a native application.

### C. Managed external server

The application downloads the model itself and runs a controlled backend on the
loopback. This allows reusing part of the HTTP client, but the port, process
health, conflicts and server readiness remain — i.e. the problems the user
wants to move away from. Not recommended as the target UX. `llama.cpp`/GGUF is
a separate possibility for the future, not a direct runtime for the designated
MLX weights.

## Model catalog and downloads

Tab **Silnik** (Engine): API / Local MLX. Tab **Modele** (Models):

- an `owner/repository` field, with a hint of the designated Gemma;
- **Sprawdź repo** (Check repository): architecture, revision, weights/tokenizer,
  size, terms;
- statuses: not downloaded → downloading → verifying → ready → loading → active;
- progress in bytes, speed, cancellation, resumption after a network drop/sleep;
- selecting a downloaded model, releasing it from RAM, deleting it with
  confirmation;
- readable errors: repository does not exist, no access, unsupported
  architecture, not enough disk/memory, corrupted or incomplete files.

### Download and storage rules

1. Use the official/adapted HF Hub interfaces with progress and cache; separate
   the HF client from our OpenAI client that blocks all redirects. HF downloads
   require correct handling of CDN redirects, without passing the HF token to
   an unauthorized host. Do not log signed CDN URLs.
2. A repository identifier, not an arbitrary command/URL/path. Only declarative
   configurations, tokenizers/chat templates and safe `safetensors` weights.
   No running repository code, `trust_remote_code`, pickles or model
   installation scripts.
3. Pin the download to the commit SHA. Verify the file manifest, sizes and the
   available checksums; protect paths against traversal/symlink escape.
4. Keep it in Application Support/SelectionTranslator/Models or a dedicated HF
   cache belonging to this application, not in the bundle or UserDefaults. Do
   not delete the shared global HF cache of other tools.
5. Do not mark a model as ready just because the downloader returned a URL: a
   cancelled snapshot may be partial. Readiness is confirmed by a complete,
   atomically written manifest after verification. Do not duplicate 3.58 GB in
   several caches without need.
6. Private/gated repository: a separate HF token in the Keychain, not the OpenAI
   key. Any acceptance of the terms must be done deliberately on HF; the
   application does not accept them silently.

## Engine, prompts and memory

- After downloading, check the configuration and compatibility before loading
  onto the GPU.
- Verify the chat template, system prompt support and the Gemma 4 EOS tokens.
  Do not blindly copy the message format from another Gemma family.
- Test both current prompts: PL→EN naturalness, typo fixes, formatted text as
  code vs real code, JSON completeness and ID invariance.
- Do not enable vision/audio in the MVP. The text path may skip their weights,
  but the real memory peaks of the whole-checkpoint loader must be measured.
- Limit the context to the measured budget, not the default 131k; for too long
  selections, report an error or plan explicit splitting — do not trim the text
  silently.
- Load one model, serialize generation, release after inactivity/memory
  pressure. Do not freeze the main thread during tokenization, loading or
  inference.
- Cancellation, the deadline and the generation identifier must work as they do
  now for the API. A helper failure/OOM shows a local model error, not "OpenAI
  API unavailable".

## Stages and effort (roughly)

| Stage | Result / gate | Estimate | Status |
|---|---|---:|---|
| 0. Gemma 4 spike | Dependency pin + concrete snapshot, working loading/generation, measured RAM/TTFT/tokens/s and JSON | 0.5–1.5 days | Pinned snapshot `2387675…` verified against the 3.33.0 registry and `Gemma4` text path; helper source and Metal smoke test ready. **Runtime run, RAM/TTFT/tokens-per-second and JSON quality still to be measured on a real Mac.** |
| 1. LocalMLXService/helper | Streaming, cancel, UI/compute separation, shared validation, helper error/death | 1–2 days | Done (weight-free IPC, cancellation and crash-recovery tests pass). |
| 2. Catalog and downloader | Metadata, progress, cache, verification, selection/deletion, HF token | 1.5–3 days | Done for public/ungated repositories: pinned revision, LFS/Git-blob checksums, progress, resumable per-file download, atomic `ready.json`, inventory/delete; no keychain HF token (gated repositories are a follow-up). |
| 3. Stabilization/distribution | Offline, sleep/wake, interrupted download, OOM, signing/helper/Metal, migrations | 1.5–3 days | Partial: helper is signed and packaged, old copies are not carried over, migration preserves settings. Real Metal build, memory-pressure release, notarization and field benchmarks remain. |

**MVP: a few days; a solid version: about 1–2 weeks of work**, if the spike
confirms support for the exact model and no license/build blocker appears. This
is significantly more than the API error alert. It is not a time promise without
a benchmark and a packaging test. First stage 0 — only then the final runtime
choice and the minimum RAM.

## Acceptance criteria

Code for every criterion below is in place and covered by the weight-free self
tests. Criteria 1, 2, 5 and 6 additionally need a **manual pass on a real
Apple Silicon Mac** (Metal toolchain, real weights, real sleep/wake) before we
call the local engine released; this repository cannot produce that evidence on
its own.

- On Apple Silicon the model is downloaded by ID with visible progress and
  verification.
- After the download and a restart, the application translates without network
  and without a running API.
- Cancellation/a late result/a helper failure does not paste text and does not
  block the application.
- Slack mentions/lists/code and plain-text whitespace pass the existing tests.
- A download after sleep/wake or a network failure resumes or gives a safe
  retry, not a fake complete model. Lack of free space does not damage the
  active model.
- The UI stays responsive during loading/generation on a weaker Mac. RAM and
  quality are measured on the target computers (at least the 8/16 GB variants
  for evaluation).
- No sending of the local selection to the API/HF and no remote fallback without
  consent.
- Old API settings, prompts, shortcut and key are not lost on update.

## Sources

- Model: https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit
- Metadata: https://huggingface.co/api/models/mlx-community/gemma-4-e2b-it-4bit
- Config: https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/raw/main/config.json
- Files/sizes: https://huggingface.co/api/models/mlx-community/gemma-4-e2b-it-4bit/tree/main?recursive=true&expand=false
- Conversion license: https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/raw/main/README.md
- Upstream: https://huggingface.co/google/gemma-4-E2B-it/raw/main/README.md
- MLX Swift LM requirements: https://github.com/ml-explore/mlx-swift-lm/blob/main/Package.swift
- Gemma 4 registry / exact model: https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLLM/LLMModelFactory.swift
- Text path and weight filtering: https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLLM/Models/Gemma4.swift
- Integrations / loading: https://github.com/ml-explore/mlx-swift-lm
- Hub / snapshots and cache: https://github.com/huggingface/swift-transformers
- Alternative runtime from the model card: https://github.com/Blaizzy/mlx-vlm/tree/main/mlx_vlm/models/gemma4
