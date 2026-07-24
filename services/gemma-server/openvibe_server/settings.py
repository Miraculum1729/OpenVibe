from functools import lru_cache
from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="OPENVIBE_", extra="ignore")

    backend: str = Field(default="litert")
    model_id: str = Field(default="google/gemma-4-E2B-it")
    litert_model_path: str = Field(default="~/.litert-lm/models/gemma-4-e2b-it/model.litertlm")
    asr_backend: str = Field(default="qwen3")
    asr_model_id: str = Field(default="Qwen/Qwen3-ASR-0.6B")
    asr_language: str | None = Field(default=None)
    asr_max_new_tokens: int = Field(default=4096)
    asr_max_inference_batch_size: int = Field(default=1)
    gemma_verification_chunk_seconds: int = Field(default=20)
    host: str = Field(default="127.0.0.1")
    port: int = Field(default=8765)
    max_new_tokens: int = Field(default=512)
    enable_mock: bool = Field(default=False)
    hf_token: str | None = Field(default=None)


@lru_cache
def get_settings() -> Settings:
    return Settings()
