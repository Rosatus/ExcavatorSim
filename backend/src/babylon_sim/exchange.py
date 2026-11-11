"""Bounded RRD import staging and export lifecycle management."""

from __future__ import annotations

import hashlib
import tempfile
import threading
import time
import uuid
from collections.abc import Callable, Iterator
from concurrent.futures import Future
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING

from .recording import ChunkedRecordingBuffer
from .replay import PlaybackApplied, ReplayCommandError, ReplayWorker
from .replay_contract import IMPORT_TOKEN_TTL_SECONDS, SourceMode

if TYPE_CHECKING:
    from .rrd import ImportedRecording


class ExchangeError(RuntimeError):
    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code


@dataclass(frozen=True)
class ImportSummary:
    token: str
    digest_sha256: str
    profile: str
    sample_count: int
    start_ns: int
    end_ns: int
    source_mode: SourceMode
    expires_in_seconds: int


@dataclass
class _StagedImport:
    token: str
    path: Path
    digest_sha256: str
    imported: ImportedRecording
    source_recording_epoch: str
    session_id: str
    expires_at: float


class RecordingExchange:
    def __init__(
        self,
        recording: ChunkedRecordingBuffer,
        replay: ReplayWorker,
        *,
        calibration_version: str,
        model_version: str,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.recording = recording
        self.replay = replay
        self.calibration_version = calibration_version
        self.model_version = model_version
        self._clock = clock
        self._temporary = tempfile.TemporaryDirectory(prefix="babylon-sim-rrd-")
        self.root = Path(self._temporary.name)
        self._operation_lock = threading.Lock()
        self._staging_lock = threading.Lock()
        self._staged: dict[str, _StagedImport] = {}
        self._session_generations: dict[str, object] = {}
        self._uploads: dict[str, int] = {}
        self._import_session: str | None = None
        self._active_export: Path | None = None
        self._closed = False

    def upload_path(self) -> Path:
        with self._staging_lock:
            self._ensure_open_locked()
            return self.root / f"upload-{uuid.uuid4().hex}.rrd"

    @contextmanager
    def upload(self, *, session_id: str) -> Iterator[tuple[Path, object]]:
        """Keep storage alive while an HTTP request owns its upload handle."""
        with self._staging_lock:
            self._ensure_open_locked()
            self._uploads[session_id] = self._uploads.get(session_id, 0) + 1
            path = self.root / f"upload-{uuid.uuid4().hex}.rrd"
            generation = self._session_generations.setdefault(session_id, object())
        try:
            yield path, generation
        finally:
            with self._staging_lock:
                self._uploads[session_id] -= 1
                if not self._uploads[session_id]:
                    self._uploads.pop(session_id)
                self._forget_inactive_session_locked(session_id)
                self._cleanup_closed_locked()

    def stage_import(
        self,
        path: Path,
        *,
        expected_recording_epoch: str,
        session_id: str,
        session_generation: object | None = None,
    ) -> ImportSummary:
        operation_started = False
        try:
            generation = self._begin_operation(session_id=session_id)
            operation_started = True
            if session_generation is not None and session_generation is not generation:
                raise ExchangeError("invalid_import_token", "import session was cancelled")
            self._cleanup_expired()
            if self.recording.recording_epoch != expected_recording_epoch:
                raise ExchangeError(
                    "stale_recording_epoch", "recording changed before import validation"
                )
            digest = _sha256(path)
            try:
                from .rrd import RrdProfileError, import_rrd

                imported = import_rrd(path, expected_model_version=self.model_version)
            except RrdProfileError as exc:
                raise ExchangeError("invalid_rrd", str(exc)) from exc
            if imported.calibration_version != self.calibration_version:
                raise ExchangeError(
                    "incompatible_calibration",
                    "RRD calibration revision does not match this BabylonSim build",
                )
            token = uuid.uuid4().hex
            staged = _StagedImport(
                token=token,
                path=path,
                digest_sha256=digest,
                imported=imported,
                source_recording_epoch=expected_recording_epoch,
                session_id=session_id,
                expires_at=self._clock() + IMPORT_TOKEN_TTL_SECONDS,
            )
            with self._staging_lock:
                self._ensure_open_locked()
                if self._session_generations.get(session_id) is not generation:
                    raise ExchangeError("invalid_import_token", "import session was cancelled")
                if self.recording.recording_epoch != expected_recording_epoch:
                    raise ExchangeError(
                        "stale_recording_epoch", "recording changed during import validation"
                    )
                self._staged[token] = staged
            return ImportSummary(
                token=token,
                digest_sha256=digest,
                profile=imported.profile,
                sample_count=imported.sample_count,
                start_ns=imported.start_ns,
                end_ns=imported.end_ns,
                source_mode=imported.source_mode,
                expires_in_seconds=IMPORT_TOKEN_TTL_SECONDS,
            )
        except Exception:
            path.unlink(missing_ok=True)
            raise
        finally:
            if operation_started:
                self._end_operation()

    def commit_import(
        self,
        token: str,
        *,
        expected_recording_epoch: str,
        session_id: str,
    ) -> Future[PlaybackApplied]:
        self._cleanup_expired()
        with self._staging_lock:
            self._ensure_open_locked()
            staged = self._staged.get(token)
            if staged is None:
                raise ExchangeError(
                    "invalid_import_token", "import token is missing, used, or expired"
                )
            if staged.session_id != session_id:
                raise ExchangeError(
                    "invalid_import_token", "import token belongs to another session"
                )
            self._staged.pop(token)
            try:
                if (
                    staged.source_recording_epoch != expected_recording_epoch
                    or self.recording.recording_epoch != expected_recording_epoch
                ):
                    raise ExchangeError(
                        "stale_recording_epoch", "recording changed before import confirmation"
                    )
                return self.replay.install_imported(
                    f"import-{token}", expected_recording_epoch, staged.imported.data
                )
            except ReplayCommandError as exc:
                raise ExchangeError(exc.code, str(exc)) from exc
            finally:
                staged.path.unlink(missing_ok=True)

    def cancel(self, token: str, *, session_id: str) -> bool:
        with self._staging_lock:
            staged = self._staged.get(token)
            if staged is None or staged.session_id != session_id:
                return False
            self._staged.pop(token)
            staged.path.unlink(missing_ok=True)
        return True

    def cancel_session(self, session_id: str) -> None:
        with self._staging_lock:
            if session_id in self._session_generations:
                self._session_generations[session_id] = object()
            cancelled = [
                staged for staged in self._staged.values() if staged.session_id == session_id
            ]
            for staged in cancelled:
                self._staged.pop(staged.token, None)
                staged.path.unlink(missing_ok=True)

    def begin_export(self, *, source_mode: SourceMode) -> Path:
        self._begin_operation()
        path = self.root / f"export-{uuid.uuid4().hex}.rrd"
        with self._staging_lock:
            self._active_export = path
        try:
            from .rrd import RrdProfileError, export_rrd

            export_rrd(
                self.recording.snapshot(),
                path,
                calibration_version=self.calibration_version,
                source_mode=source_mode,
                model_version=self.model_version,
            )
            with self._staging_lock:
                self._ensure_open_locked()
            return path
        except RrdProfileError as exc:
            self.finish_export(path)
            raise ExchangeError("export_failed", str(exc)) from exc
        except Exception:
            self.finish_export(path)
            raise

    def finish_export(self, path: Path) -> None:
        with self._staging_lock:
            # An abandoned response may finish after close. Never release a
            # newer operation's lease on a duplicate or unrelated completion.
            if path != self._active_export:
                return
            path.unlink(missing_ok=True)
            self._active_export = None
            self._operation_lock.release()
            self._cleanup_closed_locked()

    def close(self) -> None:
        with self._staging_lock:
            self._closed = True
            self._staged.clear()
            self._cleanup_closed_locked()

    def _ensure_open_locked(self) -> None:
        if self._closed:
            raise ExchangeError("server_shutting_down", "recording exchange is closed")

    def _begin_operation(self, *, session_id: str | None = None) -> object | None:
        with self._staging_lock:
            self._ensure_open_locked()
            if not self._operation_lock.acquire(blocking=False):
                raise ExchangeError("recording_operation_busy", "another RRD operation is running")
            self._import_session = session_id
            if session_id is not None:
                return self._session_generations.setdefault(session_id, object())
            return None

    def _end_operation(self) -> None:
        with self._staging_lock:
            self._operation_lock.release()
            session_id, self._import_session = self._import_session, None
            if session_id is not None:
                self._forget_inactive_session_locked(session_id)
            self._cleanup_closed_locked()

    def _forget_inactive_session_locked(self, session_id: str) -> None:
        if session_id != self._import_session and session_id not in self._uploads:
            self._session_generations.pop(session_id, None)

    def _cleanup_closed_locked(self) -> None:
        if self._closed and not self._operation_lock.locked() and not self._uploads:
            self._temporary.cleanup()

    def _cleanup_expired(self) -> None:
        now = self._clock()
        with self._staging_lock:
            expired = [item for item in self._staged.values() if item.expires_at <= now]
            for item in expired:
                self._staged.pop(item.token, None)
                item.path.unlink(missing_ok=True)


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()
