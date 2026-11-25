# Plan: local MLX models and the Hugging Face model catalog

**Status: plan only — no local engine implementation and no weight downloads.**
First, a separate API bug fix was implemented: a readable alert and safe
logging. The current API/model settings remain unchanged; we do not set an HF ID
as the model of a remote server that may not support it.

## Recommendation

Add two explicitly selectable modes:

1. **OpenAI API / OpenAI-compatible** — the current mechanism, still for Intel.
2. **Local MLX model** — a native engine on Apple Silicon, or the need to type an API address.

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

The MLX conversion card declares `license: gemma`, while the upstream card
`google/gemma-4-E2B-it` declares `apache-2.0`. We must not assume them to be the
same terms without checking. Before public distribution of support for this
model: check the files/license of the chosen revision, confirm the proper terms,
and show the links and required information to the user. Do not bundle weights
in the application.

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

| Stage | Result / gate | Estimate |
|---|---|---:|
| 0. Gemma 4 spike | Dependency pin + concrete snapshot, working loading/generation, measured RAM/TTFT/tokens/s and JSON | 0.5–1.5 days |
| 1. LocalMLXService/helper | Streaming, cancel, UI/compute separation, shared validation, helper error/death | 1–2 days |
| 2. Catalog and downloader | Metadata, progress, cache, verification, selection/deletion, HF token | 1.5–3 days |
| 3. Stabilization/distribution | Offline, sleep/wake, interrupted download, OOM, signing/helper/Metal, migrations | 1.5–3 days |

**MVP: a few days; a solid version: about 1–2 weeks of work**, if the spike
confirms support for the exact model and no license/build blocker appears. This
is significantly more than the API error alert. It is not a time promise without
a benchmark and a packaging test. First stage 0 — only then the final runtime
choice and the minimum RAM.

## Acceptance criteria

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
