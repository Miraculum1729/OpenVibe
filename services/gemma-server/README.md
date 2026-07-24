# OpenVibe Gemma Server

Local FastAPI service that accepts a WAV recording and returns polished dictation text.

The default pipeline is hybrid:

```text
WAV -> Qwen3-ASR-0.6B raw transcript -> Gemma 4 E2B cleanup -> final text
```

Accurate mode adds Gemma audio+ASR verification on roughly 20 second chunks before final cleanup.

Gemma's cleanup layer uses LiteRT-LM by default:

```bash
uv tool install litert-lm
litert-lm import \
  --from-huggingface-repo litert-community/gemma-4-E2B-it-litert-lm \
  gemma-4-E2B-it.litertlm \
  gemma-4-e2b-it
```

```bash
./scripts/run-server
```

Useful switches:

```bash
OPENVIBE_ASR_MODEL_ID=Qwen/Qwen3-ASR-0.6B
OPENVIBE_GEMMA_VERIFICATION_CHUNK_SECONDS=20
```

For a quick UI smoke test without loading the model:

```bash
OPENVIBE_ENABLE_MOCK=true uvicorn openvibe_server.app:app --host 127.0.0.1 --port 8765
```
