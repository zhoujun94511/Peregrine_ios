"""Device/simulator result file pulling and zip export helpers extracted from tools/launch/core.py."""
import os
import pathlib
import shutil
import stat
import subprocess
import tempfile
import zipfile

from core_parsers import BUNDLE_RE

DEVICE_PULL_TIMEOUT = 120
RUNNER_CONTAINER = "com.eternalengine.PeregrineRunner.xctrunner"
DEVICE_FILES = ("peregrine-events.jsonl", "peregrine-coverage.txt", "peregrine-applet.txt", "peregrine-shots.zip")
OBSERVATION_FILE = "peregrine-observations.jsonl"
OBSERVATION_MANIFEST = "peregrine-observations.manifest.json"
OBSERVATION_SEGMENTS = (OBSERVATION_FILE,) + tuple(
    "peregrine-observations-%04d.jsonl" % index for index in range(2, 9))
OBSERVATION_FILE_LIMIT = 32 * 1024 * 1024
OBSERVATION_MANIFEST_LIMIT = 256 * 1024
PREVIOUS_FOLDER = "peregrine-previous"

_CORE_MOD = None


class _NsProxy:
    def __init__(self, ns):
        self._ns = ns

    def __getattr__(self, name):
        try:
            return self._ns[name]
        except KeyError as exc:
            raise AttributeError(name) from exc


def bind_core(ns, mod_name="core"):
    global _CORE_MOD
    if mod_name == "core" or _CORE_MOD is None:
        _CORE_MOD = _NsProxy(ns)


def _core():
    if _CORE_MOD is not None:
        return _CORE_MOD
    import core
    return core

def pull_report(copied, missing):
    """One success line, plus the names that were requested and did not arrive."""
    lines = ["device files success %s" % " ".join(copied)]
    if missing:
        lines.append("device files missing %s" % " ".join(missing))
    return "\n".join(lines) + "\n"


def result_file_errors(copied, shots="off"):
    """Only unconditional results and explicitly requested screenshots are required."""
    required = ("peregrine-events.jsonl", "peregrine-coverage.txt")
    errors = ["missing device result: %s" % name for name in required if name not in copied]
    if shots != "off" and not {"peregrine-shots.zip", "peregrine-shots"}.intersection(copied):
        errors.append("missing requested screenshots: peregrine-shots.zip or peregrine-shots")
    return errors



def _collect_result_files(fetch, out, names, trace_requested, shots_folder=False):
    """Stage a fresh collection, then validate the trace exactly once before reporting success.

    fetch only receives fixed result names or names validated by load_manifest.
    A failed trace still leaves the acquired files available for diagnosis.
    """
    copied, missing, trace_errors = [], [], []
    with tempfile.TemporaryDirectory() as scratch:
        stage = pathlib.Path(scratch)

        def acquire(name, limit=None, directory=False):
            staged_path = stage / name
            found = fetch(name, staged_path, limit, directory)
            if not found:
                return False
            if staged_path.is_symlink() or not (staged_path.is_dir() if directory else staged_path.is_file()):
                raise RuntimeError("invalid result file: %s" % name)
            if limit is not None and staged_path.stat().st_size > limit:
                raise RuntimeError("file size budget: %s" % name)
            copied.append(name)
            return True

        def trace_acquire(name, limit, required=False):
            try:
                if acquire(name, limit):
                    return True
                if required:
                    missing.append(name)
                    trace_errors.append("missing observation trace file: %s" % name)
            except (OSError, RuntimeError, subprocess.TimeoutExpired) as trace_exc:
                trace_errors.append("observation trace collection %s: %s" % (name, trace_exc))
            return False

        manifest = None
        if trace_acquire(OBSERVATION_MANIFEST, OBSERVATION_MANIFEST_LIMIT):
            try:
                from observation_trace import load_manifest
                manifest = load_manifest(stage / OBSERVATION_MANIFEST)
                # Keep the acquisition boundary fixed even if a reader's contract changes.
                declared = [segment["name"] for segment in manifest["segments"]]
                if not declared or declared != list(OBSERVATION_SEGMENTS[:len(declared)]):
                    raise ValueError("unsafe observation segment names or count")
            except (OSError, ValueError, TypeError, KeyError, RecursionError) as exc:
                trace_errors.append("observation trace manifest: %s" % exc)
                manifest = None

        for name in names:
            if not acquire(name):
                missing.append(name)
        if shots_folder and "peregrine-shots.zip" not in copied:
            try:
                acquire("peregrine-shots", directory=True)
            except (OSError, RuntimeError, subprocess.TimeoutExpired):
                # Never lose already-pulled events.jsonl / coverage.txt if optional raw shots folder times out.
                pass

        if manifest is not None:
            for segment in manifest["segments"]:
                trace_acquire(segment["name"], segment["bytes"], required=True)
        elif not trace_errors:
            # No manifest is valid only for historical single-file traces. The
            # reader rejects a new storage header whose manifest has disappeared.
            trace_acquire(OBSERVATION_FILE, OBSERVATION_FILE_LIMIT, required=trace_requested)

        if OBSERVATION_FILE in copied and not trace_errors:
            try:
                from observation_trace import read_records, require_complete
                records = read_records(stage / OBSERVATION_FILE)
                try:
                    require_complete(records)
                finally:
                    records.close()
            except (OSError, ValueError, TypeError, RecursionError) as exc:
                trace_errors.append("observation trace integrity: %s" % exc)

        os.makedirs(out, exist_ok=True)
        output_dir = pathlib.Path(out)
        # A prior pull must never supply a segment missing from this collection.
        # Only the exact trace whitelist is ours to replace; unknown files stay.
        for name in (OBSERVATION_MANIFEST,) + OBSERVATION_SEGMENTS:
            target = output_dir / name
            if target.is_symlink() or target.is_file():
                target.unlink()
            elif target.exists():
                raise RuntimeError("observation trace destination is not a file: %s" % name)
        for name in copied:
            source, destination = stage / name, output_dir / name
            if source.is_dir():
                shutil.copytree(source, destination, dirs_exist_ok=True)
            else:
                shutil.copy2(source, destination)
        if trace_errors:
            raise RuntimeError("; ".join(trace_errors))
        if not copied:
            raise RuntimeError("Runner 临时目录里没有结果文件")
    return copied, missing


def _local_result_fetcher(root):
    def fetch(name, destination, limit, directory):
        source = root / name
        if source.is_symlink():
            raise RuntimeError("symlink result file: %s" % name)
        if not source.exists():
            return False
        if directory:
            if not source.is_dir():
                raise RuntimeError("invalid result directory: %s" % name)
            shutil.copytree(source, destination)
        else:
            if not source.is_file():
                raise RuntimeError("invalid result file: %s" % name)
            if limit is None:
                shutil.copy2(source, destination)
            else:
                # Check the opened file, not just a path that could be replaced
                # between stat and copy. Bound growth during the copy as well.
                flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
                with os.fdopen(os.open(source, flags), "rb") as stream:
                    info = os.fstat(stream.fileno())
                    if not stat.S_ISREG(info.st_mode):
                        raise RuntimeError("invalid result file: %s" % name)
                    if info.st_size > limit:
                        raise RuntimeError("file size budget: %s" % name)
                    count = 0
                    with destination.open("wb") as output:
                        while True:
                            chunk = stream.read(min(1024 * 1024, limit - count + 1))
                            if not chunk:
                                break
                            count += len(chunk)
                            if count > limit:
                                raise RuntimeError("file size budget: %s" % name)
                            output.write(chunk)
        return True
    return fetch


def _missing_result_file(message):
    """Only an absent optional trace may be ignored, never a transfer/access error.

    Wireless CoreDevice reports a missing container path as error 7000 with
    "Failed to retrieve the file node", the same text returned for a name that
    is not in the container. Match that phrase, not the numeric code alone.
    """
    message = message.lower()
    return any(marker in message for marker in (
        "not found", "no such file", "does not exist", "doesn't exist", "doesn’t exist",
        "object_not_found", "objectnotfound", "nsfilereadnosuchfileerror",
        "failed to retrieve the file node"))


def pull_device_files(udid, bundle_id, out, previous=False, trace_requested=False):
    names = list(DEVICE_FILES)
    folder = PREVIOUS_FOLDER + "/" if previous else ""
    if bundle_id and not previous:
        if BUNDLE_RE.fullmatch(bundle_id) is None:
            raise RuntimeError("invalid result bundle id")
        names.append("peregrine-%s.reuse.json" % bundle_id)
    if _core().is_simulator(udid):
        return pull_simulator_files(udid, names, out, previous, trace_requested)
    goios = _core().backend() == "goios"

    def fetch(name, destination, limit, directory):
        if goios:
            # fsync pulls into a directory. Give each attempt an empty directory
            # so success can never be inferred from an earlier destination file.
            with tempfile.TemporaryDirectory() as scratch:
                try:
                    _core().go_ios_run(
                        ["fsync", "--app=%s" % RUNNER_CONTAINER, "pull",
                         "--srcPath=/tmp/%s%s" % (folder, name), "--dstPath=%s" % scratch],
                        getattr(_core(), "DEVICE_PULL_TIMEOUT", DEVICE_PULL_TIMEOUT), udid)
                except RuntimeError as exc:
                    if limit is not None and not _missing_result_file(str(exc)):
                        raise
                    return False
                source = pathlib.Path(scratch) / name
                return _local_result_fetcher(source.parent)(name, destination, limit, directory)
        code, output, error = _core().run_command(
            ["xcrun", "devicectl", "device", "copy", "from", "--device", udid,
             "--domain-type", "appDataContainer", "--domain-identifier", RUNNER_CONTAINER,
             "--source", "tmp/%s%s" % (folder, name), "--destination", str(destination)],
            DEVICE_PULL_TIMEOUT)
        if code != 0:
            if limit is not None and not _missing_result_file(error or output):
                raise RuntimeError((error or output or "devicectl exited %d" % code).strip())
            return False
        return destination.exists() or destination.is_symlink()

    return _collect_result_files(fetch, out, names, trace_requested, shots_folder=True)


def pull_simulator_files(udid, names, out, previous, trace_requested=False):
    code, output, error = _core().run_command(
        ["xcrun", "simctl", "get_app_container", udid, RUNNER_CONTAINER, "data"],
        DEVICE_PULL_TIMEOUT)
    if code != 0:
        lines = (error or output or "simctl exited %d" % code).strip().splitlines()
        raise RuntimeError(lines[-1] if lines else "simctl failed")
    pulled = pathlib.Path(output.strip()) / "tmp"
    if previous:
        pulled /= PREVIOUS_FOLDER
    if pulled.is_symlink() or not pulled.is_dir():
        raise RuntimeError("Runner 临时目录里没有结果文件")
    return _collect_result_files(_local_result_fetcher(pulled), out, names, trace_requested, shots_folder=True)



def write_export(stamp, handle):
    root = "peregrine-run-%s" % stamp
    with zipfile.ZipFile(handle, "w", zipfile.ZIP_DEFLATED) as archive:
        for artifact in _core().run_artifacts(stamp):
            if os.path.isfile(artifact):
                archive.write(artifact, os.path.join(root, os.path.basename(artifact)))
                continue
            parent = os.path.dirname(artifact)
            for folder, _, files in os.walk(artifact):
                for name in files:
                    full = os.path.join(folder, name)
                    archive.write(full, os.path.join(root, os.path.relpath(full, parent)))
        status_path = os.path.join(os.path.dirname(_core().run_paths(stamp)["log"]), "run-status.json")
        if os.path.isfile(status_path):
            archive.write(status_path, os.path.join(root, "run-status.json"))
            with open(status_path, encoding="utf-8") as status_file:
                note = status_file.read()
        else:
            note = "outcome unknown: legacy run has no lifecycle status; evidence completeness is unverified.\n"
        archive.writestr(os.path.join(root, "RESULT.txt"), "Export success only means the available files were archived.\n" + note)
