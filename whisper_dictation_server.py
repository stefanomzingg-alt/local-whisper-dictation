#!/usr/bin/env python3
"""Local-only warm Whisper service for the macOS dictation app."""

from __future__ import annotations

import json
import os
import re
import sys
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from typing import Any

LOCAL_APP_SUPPORT_DIR = (
    Path(os.environ.get("HOME", str(Path.home())))
    / "Library"
    / "Application Support"
    / "WhisperDictation"
)
DEFAULT_STORAGE_DIR = LOCAL_APP_SUPPORT_DIR / "model-cache"
CONFIGURED_STORAGE_DIR = Path(
    os.environ.get("WHISPER_STORAGE", str(DEFAULT_STORAGE_DIR))
).expanduser()


def resolve_storage_dir() -> Path:
    """Keep the active model cache on the Mac, never on removable storage."""
    return CONFIGURED_STORAGE_DIR


STORAGE_DIR = resolve_storage_dir()
RECORDINGS_DIR = STORAGE_DIR / "dictation-recordings"
LOCAL_RECORDINGS_DIR = LOCAL_APP_SUPPORT_DIR / "recordings"
ALLOWED_RECORDING_DIRS = (RECORDINGS_DIR, LOCAL_RECORDINGS_DIR)
DIAGNOSTICS_PATH = LOCAL_APP_SUPPORT_DIR / "diagnostics.jsonl"
SERVER_LOG_PATH = Path.home() / "Library" / "Logs" / "WhisperDictationServer.log"
MODEL = os.environ.get("WHISPER_MODEL", "mlx-community/whisper-large-v3-turbo")
HOST = "127.0.0.1"
PORT = int(os.environ.get("WHISPER_DICTATION_PORT", "5107"))


def redact_context(value: str, limit: int = 240) -> str:
    """Keep context useful while stripping likely secrets and long identifiers."""
    cleaned = value.strip()
    cleaned = re.sub(
        r"(?i)([?&](?:api[_-]?key|token|access[_-]?token|authorization|secret|password|signature|sig)=)[^&#\s]+",
        r"\1<redacted>",
        cleaned,
    )
    cleaned = re.sub(
        r"(?i)(\b(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s?#]*)?)\?[^\s]*",
        r"\1",
        cleaned,
    )
    cleaned = re.sub(
        r"\b(?:[A-Fa-f0-9]{32,}|[1-9A-HJ-NP-Za-km-z]{32,}|[A-Za-z0-9_-]{40,})\b",
        "<redacted-id>",
        cleaned,
    )
    cleaned = re.sub(r"(?i)(Bearer\s+)[^\s]+", r"\1<redacted>", cleaned)
    return cleaned[:limit]


def append_diagnostic(severity: str, source: str, code: str, message: str) -> None:
    """Persist concise local operational events for the dashboard."""
    try:
        DIAGNOSTICS_PATH.parent.mkdir(parents=True, exist_ok=True)
        event = {
            "timestamp": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
            "severity": severity,
            "source": source,
            "code": code,
            "message": redact_context(message, 240),
        }
        with DIAGNOSTICS_PATH.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(event, ensure_ascii=False) + "\n")
    except OSError:
        # Diagnostics must never interfere with local transcription.
        pass


def diagnostic_already_recorded(code: str) -> bool:
    try:
        lines = DIAGNOSTICS_PATH.read_text(encoding="utf-8").splitlines()[-200:]
    except OSError:
        return False
    for line in reversed(lines):
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue
        if event.get("code") == code:
            return True
    return False


def import_recent_mlx_stream_failure() -> None:
    """Carry a prior native MLX abort into the structured local event log once."""
    code = "mlx_metal_stream_failure"
    if diagnostic_already_recorded(code):
        return
    try:
        log_tail = SERVER_LOG_PATH.read_text(encoding="utf-8", errors="replace")[-250_000:]
    except OSError:
        return
    if "There is no Stream(gpu, 1) in current thread." in log_tail:
        append_diagnostic(
            "error",
            "whisper-service",
            code,
            "MLX Metal stream failure ended the local transcription service; launchd restarted it.",
        )


def require_recording_path(path: Path) -> Path:
    resolved_path = path.resolve(strict=True)
    available_directories: list[Path] = []
    for directory in ALLOWED_RECORDING_DIRS:
        try:
            resolved_directory = directory.resolve(strict=True)
        except FileNotFoundError:
            # The model cache can live on a removable drive. A missing cache
            # volume must not reject a valid recording stored locally.
            continue
        available_directories.append(resolved_directory)
        if resolved_path != resolved_directory and resolved_directory in resolved_path.parents:
            return resolved_path
    allowed = ", ".join(str(directory) for directory in available_directories or ALLOWED_RECORDING_DIRS)
    raise ValueError(f"Path must be inside one of: {allowed}")


class DictationServer(HTTPServer):
    model_ready = False


class RequestHandler(BaseHTTPRequestHandler):
    server: DictationServer

    def log_message(self, format: str, *args: Any) -> None:
        sys.stdout.write("%s - %s\n" % (self.address_string(), format % args))
        sys.stdout.flush()

    def send_json(self, status: HTTPStatus, payload: dict[str, Any]) -> None:
        encoded = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)

    def read_payload(self) -> dict[str, Any]:
        size = int(self.headers.get("Content-Length", "0"))
        if size <= 0 or size > 64 * 1024:
            raise ValueError("Invalid request size")
        payload = json.loads(self.rfile.read(size).decode("utf-8"))
        if not isinstance(payload, dict):
            raise ValueError("Request body must be a JSON object")
        return payload

    def do_GET(self) -> None:
        if self.path != "/health":
            self.send_json(HTTPStatus.NOT_FOUND, {"error": "Not found"})
            return
        self.send_json(
            HTTPStatus.OK,
            {"ready": self.server.model_ready, "model": MODEL, "storage": str(STORAGE_DIR)},
        )

    def do_POST(self) -> None:
        try:
            payload = self.read_payload()
            if self.path == "/transcribe":
                audio_path = require_recording_path(Path(str(payload["audio"])))
                result = transcribe(
                    str(audio_path),
                    path_or_hf_repo=MODEL,
                    verbose=None,
                    temperature=0,
                    fp16=True,
                )
                self.send_json(
                    HTTPStatus.OK,
                    {"text": result["text"].strip(), "language": result.get("language")},
                )
            else:
                self.send_json(HTTPStatus.NOT_FOUND, {"error": "Not found"})
        except (KeyError, TypeError, ValueError, OSError, json.JSONDecodeError) as error:
            self.send_json(HTTPStatus.BAD_REQUEST, {"error": str(error)})
        except RuntimeError as error:
            message = str(error)
            append_diagnostic("error", "whisper-service", "transcription_runtime_error", message)
            status = (
                HTTPStatus.BAD_REQUEST
                if message.startswith("Failed to load audio:")
                else HTTPStatus.INTERNAL_SERVER_ERROR
            )
            self.send_json(status, {"error": message})
        except Exception as error:  # Keep the local service alive after one failed transcription.
            append_diagnostic("error", "whisper-service", "unexpected_request_error", str(error))
            self.send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(error)})


def main() -> None:
    if STORAGE_DIR.exists() and not STORAGE_DIR.is_dir():
        raise RuntimeError(f"Whisper storage is not a directory: {STORAGE_DIR}")

    os.environ.setdefault("HF_HOME", str(STORAGE_DIR / "huggingface"))
    os.environ.setdefault("HF_HUB_CACHE", str(STORAGE_DIR / "huggingface" / "hub"))
    os.environ.setdefault("XDG_CACHE_HOME", str(STORAGE_DIR / "cache"))
    RECORDINGS_DIR.mkdir(parents=True, exist_ok=True)
    LOCAL_RECORDINGS_DIR.mkdir(parents=True, exist_ok=True)
    import_recent_mlx_stream_failure()
    append_diagnostic("info", "whisper-service", "service_starting", "Starting local Whisper service.")

    import mlx.core as mx
    from mlx_whisper.transcribe import ModelHolder, transcribe

    globals()["transcribe"] = transcribe
    print(f"Loading {MODEL} from {STORAGE_DIR}...", flush=True)
    try:
        ModelHolder.get_model(MODEL, mx.float16)
    except Exception as error:
        append_diagnostic("error", "whisper-service", "model_load_failed", str(error))
        raise

    server = DictationServer((HOST, PORT), RequestHandler)
    server.model_ready = True
    append_diagnostic("info", "whisper-service", "service_ready", f"Local Whisper service ready with {MODEL}.")
    print(f"Oratype local transcription service ready on http://{HOST}:{PORT}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
