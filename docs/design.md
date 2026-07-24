# OpenVibe Design Notes

## Product scope

The first open-source milestone is a small, local-first macOS utility:

1. Press a hotkey or menu bar item.
2. Speak naturally for up to 30 seconds.
3. OpenVibe removes filler words, repeated phrases, and false starts.
4. The final text is pasted into the active app.

## Privacy model

- Audio files are temporary and deleted after the request.
- The default inference target is `127.0.0.1`.
- History is not stored in the MVP.
- No telemetry is included.

## Model strategy

Gemma 4 E2B is the target because it has native audio input on the small model line. The first backend uses Hugging Face Transformers for correctness and availability. A later Apple Silicon backend can use MLX or Core ML once conversion and audio processor support are settled.

## macOS integration

The menu bar process owns:

- Status item and menu.
- Global hotkey.
- Audio capture.
- Frontmost app detection.
- Pasteboard insertion.

The Python server owns:

- Model loading.
- Audio prompt construction.
- Dictation cleanup prompt.
- Optional app-specific style hinting.
