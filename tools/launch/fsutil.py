"""Small filesystem helpers shared by the host tooling: atomic writes and advisory file locks."""
from __future__ import annotations

import contextlib
import os
import tempfile
import time
from pathlib import Path
from typing import Iterator

try:  # pragma: no cover - fcntl is unavailable on Windows only
    import fcntl
except ImportError:  # pragma: no cover
    fcntl = None  # type: ignore[assignment]

try:  # pragma: no cover - msvcrt is Windows only
    import msvcrt
except ImportError:  # pragma: no cover
    msvcrt = None  # type: ignore[assignment]


def atomic_write_text(path: Path | str, text: str, *, encoding: str = "utf-8", mode: int | None = 0o644) -> None:
    """Write ``text`` to ``path`` via a temp file in the same directory and ``os.replace``.

    Readers never observe a truncated or half-written file, and a crash leaves the old content intact.
    """
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=target.name + ".", suffix=".tmp", dir=str(target.parent))
    try:
        with os.fdopen(fd, "w", encoding=encoding) as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
        if mode is not None:
            os.chmod(tmp_name, mode)
        os.replace(tmp_name, target)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(tmp_name)
        raise


@contextlib.contextmanager
def file_lock(path: Path | str) -> Iterator[None]:
    """Exclusive advisory lock on ``<path>.lock`` held for the duration of the ``with`` block."""
    lock_path = Path(str(path) + ".lock")
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    handle = open(lock_path, "a+b")
    locked = False
    try:
        if fcntl is not None:
            fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
            locked = True
        elif msvcrt is not None:
            handle.seek(0, os.SEEK_END)
            if handle.tell() == 0:
                handle.write(b"\0")
                handle.flush()
            handle.seek(0)
            deadline = time.time() + 30
            while True:
                try:
                    msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
                    locked = True
                    break
                except OSError:
                    if time.time() >= deadline:
                        raise
                    time.sleep(0.05)
        yield
    finally:
        try:
            if locked and fcntl is not None:
                fcntl.flock(handle.fileno(), fcntl.LOCK_UN)
            elif locked and msvcrt is not None:
                handle.seek(0)
                msvcrt.locking(handle.fileno(), msvcrt.LK_UNLCK, 1)
        finally:
            handle.close()


def iter_lines(path: Path | str, *, encoding: str = "utf-8") -> Iterator[str]:
    """Stream a text file line by line (events files can reach hundreds of MB; never ``read_text()`` them)."""
    try:
        with open(path, "r", encoding=encoding, errors="ignore", newline="") as handle:
            for line in handle:
                yield line.rstrip("\r\n")
    except OSError:
        return
