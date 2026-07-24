# OpenVibe

OpenVibe is an open-source, local-first macOS voice input prototype inspired by Typeless. It records from the menu bar, sends a WAV clip to a local hybrid dictation service, receives polished text, and pastes it into whichever app is active.

## What works now

- macOS menu bar app built with Swift/AppKit.
- Global hotkey: `Option + Space` starts or stops recording.
- Mono 16 kHz WAV recording with long-form server processing.
- Local HTTP dictation endpoint at `127.0.0.1:8765`.
- Text insertion through the system pasteboard.
- App-aware style hints for email, chat, and developer tools.
- Qwen3-ASR + Gemma 4 E2B hybrid pipeline.
- Mock server mode for UI testing without loading the model.

## Architecture

```text
OpenVibeMac
  -> AVAudioRecorder writes a temporary WAV
  -> POST /v1/dictate multipart form
  -> Qwen3-ASR-0.6B transcribes raw speech
  -> optional Gemma 4 E2B audio+ASR verification in ~20s chunks
  -> Gemma 4 E2B cleans, formats, applies dictionary/style hints
  -> polished text
  -> paste into the frontmost app
```

The default `hybrid` pipeline uses Qwen3-ASR as the acoustic front end and Gemma 4 E2B as the text editor. This keeps speech recognition accurate while preserving the Typeless-like cleanup layer: filler removal, repeated phrase cleanup, self-correction handling, app-aware tone, Chinese variant control, and personal dictionary correction.

The macOS settings window offers three model modes: Fast uses Qwen3-ASR plus Gemma text cleanup, Accurate adds Gemma audio verification for each ~20 second chunk, and Auto uses the fast path for short clips while verifying longer clips.

## Quick start

Prerequisites:

- macOS 14+
- Xcode Command Line Tools
- Python 3.11 or 3.12 for the local server
- A Hugging Face account/token if the Gemma repository requires gated access in your environment

Start the local hybrid server:

```bash
./scripts/run-server
```

The first run installs the Python extras for Qwen3-ASR and LiteRT-LM into `.venv`. Gemma's text cleanup layer expects this imported LiteRT-LM model:

```bash
uv tool install litert-lm
litert-lm import \
  --from-huggingface-repo litert-community/gemma-4-E2B-it-litert-lm \
  gemma-4-E2B-it.litertlm \
  gemma-4-e2b-it
```

For a fast smoke test without loading Gemma:

```bash
./scripts/run-mock-server
```

Start the macOS menu bar app:

```bash
./scripts/run-mac
```

Build a local `.app` bundle:

```bash
./scripts/package-mac
```

If `swift build` is blocked by Xcode license setup, the direct compiler fallback avoids SwiftPM and `xcrun`:

```bash
./scripts/package-mac-direct
```

The first run needs macOS permissions:

- Microphone permission for recording.
- Accessibility permission if paste events are blocked by the target app.

## Configuration

The server reads environment variables with the `OPENVIBE_` prefix:

```bash
OPENVIBE_BACKEND=litert
OPENVIBE_ASR_BACKEND=qwen3
OPENVIBE_ASR_MODEL_ID=Qwen/Qwen3-ASR-0.6B
OPENVIBE_ASR_LANGUAGE=
OPENVIBE_GEMMA_VERIFICATION_CHUNK_SECONDS=20
OPENVIBE_LITERT_MODEL_PATH=~/.litert-lm/models/gemma-4-e2b-it/model.litertlm
OPENVIBE_MODEL_ID=google/gemma-4-E2B-it
OPENVIBE_HF_TOKEN=hf_...
OPENVIBE_MAX_NEW_TOKENS=512
OPENVIBE_ENABLE_MOCK=false
```

To use the Transformers Gemma backend instead of LiteRT-LM:

```bash
OPENVIBE_BACKEND=transformers ./scripts/run-server
```

If you use the local system proxy described in the project notes:

```bash
export HTTPS_PROXY=http://127.0.0.1:7897
export HTTP_PROXY=http://127.0.0.1:7897
```

## Roadmap

- Package the Swift executable as a signed `.app` with `Info.plist` permission strings.
- Add a preferences window for hotkey, language, tone, and personal dictionary.
- Add selected-text editing commands.
- Add local history with encryption-at-rest.
- Add MLX/Core ML inference path for better Apple Silicon latency.
- Add streaming or chunked inference once model/runtime support is reliable.

## Repository

Default Git identity for this project:

```bash
git config user.email "pfp23@mails.tsinghua.edu.cn"
```
