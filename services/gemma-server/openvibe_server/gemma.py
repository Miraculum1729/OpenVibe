from __future__ import annotations

import os
import time
import wave
from pathlib import Path
from tempfile import NamedTemporaryFile
from typing import BinaryIO

from .prompts import (
    POLISH_PROMPT,
    VERIFY_ASR_PROMPT,
    app_style_hint,
    audit_command_prompt,
    chinese_variant_hint,
    dictionary_hint,
    output_mode_hint,
)
from .settings import Settings


class GemmaDictationEngine:
    POLISH_TEXT_CHAR_BUDGET = 1200

    def __init__(self, settings: Settings):
        self.settings = settings
        self.processor = None
        self.model = None
        self.litert_engine = None
        self.asr_model = None

    def load(self) -> None:
        if self.settings.enable_mock:
            return
        self._load_asr()
        self._load_text_model()

    def _load_text_model(self) -> None:
        if self.settings.backend == "litert":
            self._load_litert()
            return

        from transformers import AutoModelForMultimodalLM, AutoProcessor

        kwargs = {}
        if self.settings.hf_token:
            kwargs["token"] = self.settings.hf_token

        self.processor = AutoProcessor.from_pretrained(self.settings.model_id, **kwargs)
        self.model = AutoModelForMultimodalLM.from_pretrained(
            self.settings.model_id,
            dtype="auto",
            device_map="auto",
            **kwargs,
        )

    def dictate(
        self,
        audio_file: BinaryIO,
        filename: str,
        active_app: str | None,
        chinese_variant: str | None,
        output_mode: str | None,
        model_mode: str | None,
        dictionary_terms: str | None,
    ) -> dict:
        started = time.perf_counter()
        suffix = Path(filename or "speech.wav").suffix or ".wav"

        with NamedTemporaryFile(suffix=suffix, delete=False) as tmp:
            tmp.write(audio_file.read())
            audio_path = tmp.name

        try:
            if self.settings.enable_mock:
                text = "[mock] OpenVibe is ready. Start the Gemma server without OPENVIBE_ENABLE_MOCK for real dictation."
            else:
                text = self._generate_hybrid_dictation(
                    audio_path,
                    active_app,
                    chinese_variant,
                    output_mode,
                    model_mode,
                    dictionary_terms,
                )
        finally:
            try:
                os.unlink(audio_path)
            except OSError:
                pass

        latency_ms = int((time.perf_counter() - started) * 1000)
        return {"text": text.strip(), "language": None, "latencyMs": latency_ms}

    def transcribe(
        self,
        audio_file: BinaryIO,
        filename: str,
        dictionary_terms: str | None,
        chinese_variant: str | None = None,
    ) -> dict:
        started = time.perf_counter()
        suffix = Path(filename or "speech.wav").suffix or ".wav"

        with NamedTemporaryFile(suffix=suffix, delete=False) as tmp:
            tmp.write(audio_file.read())
            audio_path = tmp.name

        try:
            text = "" if self.settings.enable_mock else self._transcribe_asr(audio_path, dictionary_terms)
            if text.strip() and chinese_variant and chinese_variant != "simplified":
                text = self._convert_script(text.strip(), chinese_variant)
        finally:
            try:
                os.unlink(audio_path)
            except OSError:
                pass

        latency_ms = int((time.perf_counter() - started) * 1000)
        return {"text": text.strip(), "language": None, "latencyMs": latency_ms}

    def _generate_hybrid_dictation(
        self,
        audio_path: str,
        active_app: str | None,
        chinese_variant: str | None,
        output_mode: str | None,
        model_mode: str | None,
        dictionary_terms: str | None,
    ) -> str:
        should_verify = self._should_verify_audio(audio_path, model_mode)
        raw_text = (
            self._verify_audio_with_gemma(audio_path, active_app, chinese_variant, dictionary_terms)
            if should_verify
            else self._transcribe_asr(audio_path, dictionary_terms)
        )
        if not raw_text.strip():
            return ""
        if output_mode == "verbatim":
            if chinese_variant and chinese_variant != "simplified":
                return self._convert_script(raw_text.strip(), chinese_variant)
            return raw_text.strip()
        return self._polish_text_safely(raw_text, active_app, chinese_variant, output_mode, dictionary_terms)

    def _should_verify_audio(self, audio_path: str, model_mode: str | None) -> bool:
        if model_mode == "fast":
            return False
        if model_mode == "accurate":
            return True
        duration = self._wav_duration_seconds(audio_path)
        return duration > 12

    def _verify_audio_with_gemma(
        self,
        audio_path: str,
        active_app: str | None,
        chinese_variant: str | None,
        dictionary_terms: str | None,
    ) -> str:
        window_seconds = max(5, min(25, self.settings.gemma_verification_chunk_seconds))
        chunk_paths = self._split_wav(audio_path, window_seconds)
        try:
            corrected_parts: list[str] = []
            for chunk_path in chunk_paths:
                asr_text = self._transcribe_asr(chunk_path, dictionary_terms).strip()
                if not asr_text:
                    continue
                corrected = self._verify_asr_chunk(chunk_path, asr_text, active_app, chinese_variant, dictionary_terms)
                corrected_parts.append((corrected or asr_text).strip())
            return "\n".join(part for part in corrected_parts if part)
        finally:
            for chunk_path in chunk_paths:
                try:
                    os.unlink(chunk_path)
                except OSError:
                    pass

    def polish(
        self,
        text: str,
        active_app: str | None,
        chinese_variant: str | None,
        output_mode: str | None,
        dictionary_terms: str | None,
    ) -> dict:
        started = time.perf_counter()
        if self.settings.enable_mock:
            polished = text
        else:
            polished = self._polish_text_safely(text, active_app, chinese_variant, output_mode, dictionary_terms)

        latency_ms = int((time.perf_counter() - started) * 1000)
        return {"text": polished.strip(), "language": None, "latencyMs": latency_ms}

    def audit_command(self, text: str) -> dict:
        started = time.perf_counter()
        if self.settings.enable_mock or not text.strip():
            return {"safe": True, "reason": "No command to audit"}

        prompt = audit_command_prompt(text.strip())
        result = self._generate_text(prompt).strip()
        result_upper = result.upper()

        safe = result_upper.startswith("SAFE") and not result_upper.startswith("SAFE:")
        if safe:
            reason = result[len("SAFE"):].lstrip(": ").strip() or "Command appears safe"
        elif result_upper.startswith("UNSAFE"):
            reason = result[len("UNSAFE"):].lstrip(": ").strip() or "Potential security risk"
        else:
            safe = True
            reason = "Unable to classify"

        latency_ms = int((time.perf_counter() - started) * 1000)
        return {"safe": safe, "reason": reason, "latencyMs": latency_ms}

    def _load_litert(self) -> None:
        if self.litert_engine is not None:
            return

        import litert_lm

        model_path = Path(self.settings.litert_model_path).expanduser()
        if not model_path.exists():
            raise FileNotFoundError(
                f"LiteRT-LM model not found at {model_path}. "
                "Run: litert-lm import --from-huggingface-repo "
                "litert-community/gemma-4-E2B-it-litert-lm "
                "gemma-4-E2B-it.litertlm gemma-4-e2b-it"
            )

        self.litert_engine = litert_lm.Engine(
            str(model_path),
            audio_backend=litert_lm.Backend.CPU,
            max_num_tokens=max(1024, self.settings.max_new_tokens * 4),
        )

    def _load_asr(self) -> None:
        if self.asr_model is not None:
            return
        if self.settings.asr_backend != "qwen3":
            raise ValueError(f"Unsupported OpenVibe ASR backend: {self.settings.asr_backend}")

        try:
            import torch
            from qwen_asr import Qwen3ASRModel
        except ImportError as exc:
            raise ImportError(
                "Qwen3-ASR backend is not installed. Run: "
                "uv pip install -e services/gemma-server[hybrid]"
            ) from exc

        kwargs = {
            "max_inference_batch_size": self.settings.asr_max_inference_batch_size,
            "max_new_tokens": self.settings.asr_max_new_tokens,
        }
        if self.settings.hf_token:
            kwargs["token"] = self.settings.hf_token
        if torch.cuda.is_available():
            kwargs["device_map"] = "cuda:0"
            kwargs["dtype"] = torch.bfloat16
        else:
            kwargs["device_map"] = "cpu"
            kwargs["dtype"] = torch.float32

        self.asr_model = Qwen3ASRModel.from_pretrained(self.settings.asr_model_id, **kwargs)

    def _transcribe_asr(self, audio_path: str, dictionary_terms: str | None) -> str:
        if self.asr_model is None:
            self._load_asr()

        kwargs = {}
        context = self._build_asr_context(dictionary_terms)
        if context:
            kwargs["context"] = context
        if self.settings.asr_language:
            kwargs["language"] = self.settings.asr_language

        result = self.asr_model.transcribe(audio_path, **kwargs)
        return self._extract_asr_text(result)

    def _build_asr_context(self, dictionary_terms: str | None) -> str:
        if not dictionary_terms:
            return ""
        terms = [line.strip() for line in dictionary_terms.splitlines() if line.strip()]
        if not terms:
            return ""
        return "Personal dictionary terms: " + ", ".join(terms[:50])

    def _extract_asr_text(self, result: object) -> str:
        if isinstance(result, str):
            return result
        if isinstance(result, dict):
            value = result.get("text") or result.get("transcription") or result.get("content")
            return self._extract_asr_text(value) if value is not None else ""
        if isinstance(result, list):
            parts = []
            for item in result:
                parts.append(self._extract_asr_text(item))
            return "\n".join(part for part in parts if part)
        for attr in ("text", "transcription", "content"):
            value = getattr(result, attr, None)
            if value is not None:
                return self._extract_asr_text(value)
        return str(result)

    def _verify_asr_chunk(
        self,
        audio_path: str,
        asr_text: str,
        active_app: str | None,
        chinese_variant: str | None,
        dictionary_terms: str | None,
    ) -> str:
        prompt = self._build_verification_prompt(asr_text, active_app, chinese_variant, dictionary_terms)
        if self.settings.backend == "litert":
            return self._verify_asr_chunk_litert(audio_path, prompt)
        if self.settings.backend != "transformers":
            raise ValueError(f"Unsupported OpenVibe backend: {self.settings.backend}")

        if self.processor is None or self.model is None:
            self.load()

        messages = [
            {
                "role": "user",
                "content": [
                    {"type": "audio", "audio": audio_path},
                    {"type": "text", "text": prompt},
                ],
            }
        ]
        inputs = self.processor.apply_chat_template(
            messages,
            tokenize=True,
            return_dict=True,
            return_tensors="pt",
            add_generation_prompt=True,
        ).to(self.model.device)
        input_len = inputs["input_ids"].shape[-1]
        outputs = self.model.generate(
            **inputs,
            max_new_tokens=self.settings.max_new_tokens,
            do_sample=False,
        )
        response = self.processor.decode(outputs[0][input_len:], skip_special_tokens=False)
        parsed = self.processor.parse_response(response)
        return parsed if isinstance(parsed, str) else str(parsed)

    def _verify_asr_chunk_litert(self, audio_path: str, prompt: str) -> str:
        if self.litert_engine is None:
            self._load_litert()

        message = {
            "role": "user",
            "content": [
                {"type": "audio", "path": audio_path},
                {"type": "text", "text": prompt},
            ],
        }

        with self.litert_engine.create_conversation() as conversation:
            response = conversation.send_message(message)

        content = response.get("content", [])
        if isinstance(content, list):
            return "".join(part.get("text", "") for part in content if isinstance(part, dict))
        return str(content)

    def _generate_text(self, prompt: str) -> str:
        if self.settings.backend == "litert":
            if self.litert_engine is None:
                self._load_litert()
            message = {"role": "user", "content": [{"type": "text", "text": prompt}]}
            with self.litert_engine.create_conversation() as conversation:
                response = conversation.send_message(message)
            content = response.get("content", [])
            if isinstance(content, list):
                return "".join(part.get("text", "") for part in content if isinstance(part, dict))
            return str(content)

        if self.processor is None or self.model is None:
            self.load()
        messages = [{"role": "user", "content": [{"type": "text", "text": prompt}]}]
        inputs = self.processor.apply_chat_template(
            messages,
            tokenize=True,
            return_dict=True,
            return_tensors="pt",
            add_generation_prompt=True,
        ).to(self.model.device)
        input_len = inputs["input_ids"].shape[-1]
        outputs = self.model.generate(
            **inputs,
            max_new_tokens=self.settings.max_new_tokens,
            do_sample=False,
        )
        response = self.processor.decode(outputs[0][input_len:], skip_special_tokens=False)
        parsed = self.processor.parse_response(response)
        return parsed if isinstance(parsed, str) else str(parsed)

    def _polish_text_safely(
        self,
        text: str,
        active_app: str | None,
        chinese_variant: str | None,
        output_mode: str | None,
        dictionary_terms: str | None,
        depth: int = 0,
    ) -> str:
        text = text.strip()
        if not text:
            return ""

        if len(text) <= self.POLISH_TEXT_CHAR_BUDGET:
            prompt = self._build_polish_prompt(text, active_app, chinese_variant, output_mode, dictionary_terms)
            return self._generate_text(prompt)

        chunks = self._split_text_for_polish(text, self.POLISH_TEXT_CHAR_BUDGET)
        polished_parts: list[str] = []
        for chunk in chunks:
            prompt = self._build_polish_prompt(chunk, active_app, chinese_variant, output_mode, dictionary_terms)
            polished_parts.append(self._generate_text(prompt).strip())

        merged = "\n".join(part for part in polished_parts if part)
        if depth >= 3:
            return merged
        return self._polish_text_safely(
            merged,
            active_app,
            chinese_variant,
            output_mode,
            dictionary_terms,
            depth + 1,
        )

    def _split_text_for_polish(self, text: str, max_chars: int) -> list[str]:
        lines = [line for line in text.splitlines() if line.strip()]
        chunks: list[str] = []
        current: list[str] = []
        current_len = 0

        for line in lines:
            if len(line) > max_chars:
                if current:
                    chunks.append("\n".join(current))
                    current = []
                    current_len = 0
                for start in range(0, len(line), max_chars):
                    chunks.append(line[start : start + max_chars])
                continue

            next_len = current_len + len(line) + 1
            if current and next_len > max_chars:
                chunks.append("\n".join(current))
                current = [line]
                current_len = len(line)
            else:
                current.append(line)
                current_len = next_len

        if current:
            chunks.append("\n".join(current))
        return chunks

    def _build_verification_prompt(
        self,
        asr_text: str,
        active_app: str | None,
        chinese_variant: str | None,
        dictionary_terms: str | None,
    ) -> str:
        parts = [VERIFY_ASR_PROMPT]
        if chinese_variant and chinese_variant != "simplified":
            parts.append(
                "IMPORTANT: Script conversion overrides the 'Correct only' rule above. "
                "Convert ALL Simplified Chinese characters to Traditional Chinese as instructed below."
            )
        parts.append(chinese_variant_hint(chinese_variant))
        style = app_style_hint(active_app)
        if style:
            parts.append(f"Context hint: {style}")
        personal_dictionary = dictionary_hint(dictionary_terms)
        if personal_dictionary:
            parts.append(personal_dictionary)
        parts.append(f"ASR transcript to verify:\n{asr_text}")
        return "\n".join(parts)

    def _build_polish_prompt(
        self,
        text: str,
        active_app: str | None,
        chinese_variant: str | None,
        output_mode: str | None,
        dictionary_terms: str | None,
    ) -> str:
        parts = [POLISH_PROMPT, output_mode_hint(output_mode), chinese_variant_hint(chinese_variant)]
        style = app_style_hint(active_app)
        if style:
            parts.append(f"Context hint: {style}")
        personal_dictionary = dictionary_hint(dictionary_terms)
        if personal_dictionary:
            parts.append(personal_dictionary)
        parts.append(f"Segments:\n{text}")
        return "\n".join(parts)

    def _convert_script(self, text: str, chinese_variant: str) -> str:
        if not text.strip():
            return text
        target = "Taiwan" if chinese_variant == "traditional_taiwan" else "Hong Kong"
        prompt = (
            f"Convert the following text to Traditional Chinese ({target}). "
            f"Output only the converted text, nothing else:\n\n{text}"
        )
        return self._generate_text(prompt).strip()

    def _wav_duration_seconds(self, audio_path: str) -> float:
        try:
            with wave.open(audio_path, "rb") as source:
                return source.getnframes() / float(source.getframerate())
        except wave.Error:
            return 0

    def _split_wav(self, audio_path: str, window_seconds: int) -> list[str]:
        minimum_tail_seconds = 3
        with wave.open(audio_path, "rb") as source:
            params = source.getparams()
            frame_rate = source.getframerate()
            total_frames = source.getnframes()
            chunk_frames = int(window_seconds * frame_rate)
            minimum_tail_frames = int(minimum_tail_seconds * frame_rate)

            ranges: list[tuple[int, int]] = []
            start = 0
            while start < total_frames:
                end = min(start + chunk_frames, total_frames)
                ranges.append((start, end))
                start = end

            if len(ranges) > 1:
                last_start, last_end = ranges[-1]
                previous_start, previous_end = ranges[-2]
                if last_end - last_start < minimum_tail_frames and last_end - previous_start <= 30 * frame_rate:
                    ranges[-2] = (previous_start, last_end)
                    ranges.pop()

            paths: list[str] = []
            for start, end in ranges:
                source.setpos(start)
                frames = source.readframes(end - start)
                with NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
                    chunk_path = tmp.name
                with wave.open(chunk_path, "wb") as target:
                    target.setparams(params)
                    target.writeframes(frames)
                paths.append(chunk_path)
            return paths
