# tinyASR (in-process, Apache-2.0)

tinyASR is an on-device speech recognizer (Zipformer2/TDT, INT4 `.tzf` language packs,
16 kHz mono float input) from https://github.com/dkaraush/tinyasr, licensed under
Apache-2.0. This repository links its C library **in-process**: `Scripts/build-tinyasr.sh`
builds a static `TinyASR.xcframework` from the pinned upstream commit and
`OpenSuperWhisperCore` links it. No helper executable is built, bundled or spawned.

## Attribution and licenses

- tinyASR runtime and C API (`tinyasr.h`, `tinylid.h`), upstream commit
  `82df8aaa266baacd80f54f80459028dd24e55b31` (Apache-2.0), see `ThirdParty/TinyASR/LICENSE`.
- Local modification: `ThirdParty/TinyASR/no-eh-personality-on-apple.patch` restricts upstream's
  no_std `rust_eh_personality` stub to Android. Apple's precompiled `core`/`alloc` do not need
  it, and FluidAudio's `NemoTextProcessing` static library (`libtext_processing_rs.a`, Rust std)
  defines the same global symbol; without the patch the app fails to link with
  `duplicate symbol '_rust_eh_personality'`.
  TinyASRSwift 0.3.0's prebuilt xcframework was tried first and hits that same duplicate-symbol
  link failure (it uses the default std build), so the upstream source is built directly.
- Silero VAD (`silero_vad.onnx`): MIT, https://github.com/snakers4/silero-vad.
- Model files (`*.tzf`, `silero_vad.onnx`, `tinylid.bin`, `tinypar.tpar`): downloaded at runtime
  from https://huggingface.co/TelegramMessenger/TinyASR at the pinned revision below; Apache-2.0.
  They are not bundled in the repository or app.

## Build

`Scripts/build-tinyasr.sh` (called by `run.sh`, `notarize_app.sh` and
`build-release-unsigned.sh`) clones upstream at the pinned commit, applies the local patch and
runs:

```bash
cargo build --release --no-default-features --features c-api --target <target>
```

for macOS arm64/x86_64, iOS arm64 and iOS Simulator arm64/x86_64, then `lipo` + `xcodebuild
-create-xcframework` into `OpenSuperWhisperCore/Binaries/TinyASR.xcframework` (gitignored).
The `no_std` static library is ~10 MB per slice (vs ~48 MB with std), has no Rust std to collide
with FluidAudio, and is single-threaded (`tinyasr_set_threads`/`tinyasr_set_parallel_for` are
no-ops); it loads models from bytes via `tinyasr_load` and paragraph data via `tinyasr_set_para`.
The script needs `cargo`, `rustc` and the five Rust targets (`rustup target add ...` if rustup is
on PATH). `FORCE=1` rebuilds cleanly.

## Pinned model catalog

`TinyASRModels` in `OpenSuperWhisperCore` pins Hugging Face revision
`688bb321efd4609a4ff1378647faba0a6ce4e48e` and SHA-256 for both the gzipped download and the
unpacked file (`models.json` format version 10):

| File | Languages / purpose | Download | Unpacked |
|---|---|---|---|
| `en-ru-uk.tzf` | `en`, `ru`, `uk` | 33,400,935 B | 38,257,705 B |
| `tr-az.tzf` | `tr`, `az` | 31,313,496 B | 37,020,527 B |
| `silero_vad.onnx` | speech detection (required) | 1,936,861 B | 2,204,103 B |
| `tinylid.bin` | language identification asset (downloaded, auto-detect deferred) | 3,877,996 B | 4,443,098 B |
| `tinypar.tpar` | paragraph/line breaks | 714,826 B | 809,036 B |

The manager verifies the gzip archive's SHA-256 while streaming, decompresses with `Compression`
(no subprocess), verifies the unpacked SHA-256 and size, and atomically moves the file into
`Application Support/<bundle id>/TinyASR/`. The upstream version rule (`tinyasr_version()`, 10)
selects one entry per language code.

## What this slice does

- `EngineKind.tinyASR` (`"tinyasr"`), `EngineCapabilities` (`.terms` field context, languages
  `en`/`tr`), `ModelCatalog`, the menu-bar model picker, regeneration picker and remote fallback.
- `TinyASREngine`: the file pass, which produces the inserted text. Reuses `AudioPCMConverter` (16 kHz mono,
  multichannel mix, `QuietClipGain`), feeds 0.5 s chunks to `tinyasr_file_push`, passes field
  terms as `tinyasr_file_set_context(hotwords)`, renders the returned words, and finishes
  through `TranscriptionPostProcessing.finish` (autocorrect + custom dictionary + no-speech).
- `TinyASRLiveStream`: live text in the recording bubble, Home and the assistant panel's reply bar.
  Microphone buffers go to a `tinyasr_session_*` on the model the engine has loaded (shared through
  a weak cache in `TinyASRRuntime`). Channels are mixed as in the file pass. Words that are new or
  rewritten since the previous update are reported apart from the settled ones, for the accent
  colour. It is a preview only and never becomes the inserted text, except for the existing
  fallback when the file pass of a very short clip comes back empty.
- Settings → Models → tinyASR: a card and a Languages group with English and Turkish rows that
  download, verify, unpack and activate the engine and language.
- Tests: catalog/resolve/gzip/manager unit tests always run; the real download + English and
  Turkish transcription test is gated by `OSW_TINYASR_DOWNLOAD=1` because it fetches ~66 MB:
  `TEST_RUNNER_OSW_TINYASR_DOWNLOAD=1 ./Scripts/test-core.sh macos`. The live stream on the real
  Turkish model is gated by `TEST_RUNNER_OSW_TINYASR_MODELS=<folder with the unpacked files>`.

## Deferred

- Live Typing (inserting words into the target app while speaking).
- TinyLID automatic language detection (asset is downloaded; UI keeps explicit `en`/`tr`).
- Threaded inference (default-std build with a std-collision-free link, or host parallel-for).
- Onboarding language-pack step and release packaging of the license files.
- Upstream security-audit follow-up (#176): `panic=abort` and malformed model handling; mitigated
  here by pinned SHA-256 verification for every model file.
