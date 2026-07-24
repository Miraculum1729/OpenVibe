from contextlib import asynccontextmanager

from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import JSONResponse

from .gemma import GemmaDictationEngine
from .settings import get_settings

settings = get_settings()
engine = GemmaDictationEngine(settings)


@asynccontextmanager
async def lifespan(app: FastAPI):
    if not settings.enable_mock:
        engine.load()
    yield


app = FastAPI(title="OpenVibe Gemma Server", version="0.1.0", lifespan=lifespan)


@app.get("/health")
def health() -> dict:
    return {
        "ok": True,
        "pipeline": "hybrid",
        "backend": settings.backend,
        "asr": settings.asr_model_id,
        "model": settings.litert_model_path if settings.backend == "litert" else settings.model_id,
        "mock": settings.enable_mock,
    }


@app.post("/v1/dictate")
async def dictate(
    audio: UploadFile = File(...),
    active_app: str | None = Form(default=None),
    chinese_variant: str | None = Form(default="simplified"),
    output_mode: str | None = Form(default="dictate"),
    model_mode: str | None = Form(default="auto"),
    dictionary_terms: str | None = Form(default=""),
) -> JSONResponse:
    try:
        result = engine.dictate(
            audio.file,
            audio.filename or "speech.wav",
            active_app,
            chinese_variant,
            output_mode,
            model_mode,
            dictionary_terms,
        )
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    return JSONResponse(result)


@app.post("/v1/transcribe")
async def transcribe(
    audio: UploadFile = File(...),
    chinese_variant: str | None = Form(default="simplified"),
    dictionary_terms: str | None = Form(default=""),
) -> JSONResponse:
    try:
        result = engine.transcribe(
            audio.file,
            audio.filename or "speech.wav",
            dictionary_terms,
            chinese_variant,
        )
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    return JSONResponse(result)


@app.post("/v1/polish")
async def polish(
    text: str = Form(...),
    active_app: str | None = Form(default=None),
    chinese_variant: str | None = Form(default="simplified"),
    output_mode: str | None = Form(default="dictate"),
    dictionary_terms: str | None = Form(default=""),
) -> JSONResponse:
    try:
        result = engine.polish(text, active_app, chinese_variant, output_mode, dictionary_terms)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    return JSONResponse(result)


@app.post("/v1/audit-command")
async def audit_command(
    text: str = Form(...),
) -> JSONResponse:
    try:
        result = engine.audit_command(text)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    return JSONResponse(result)
