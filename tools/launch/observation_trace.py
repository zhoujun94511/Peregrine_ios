"""Bounded, local observation transport codec. No device, build or network.

v2 reuses the last eligible inline frame and snapshot, independently.
An explicit structure_payload_version=1 header adds one <=256KiB raw-structure
slot. Structural references do not seed that slot. Reconstructed inline
containers may seed a whole-frame slot; whole-frame references never do.
With this capability EVERY complete inline container seeds its whole slot;
the writer's 1KiB compression minimum does not affect source qualification.
Run + source sequence address the slot; references never populate a slot.
Expand before existing semantic Gate/Ledger replay. Transport validity alone
is not a successful exploration run. Historical v1 records remain readable.
Multipart storage keeps one decoder across at most eight bounded segments.
CLI expansion produces legacy v1 JSONL, capped at 32 MiB and 20000 records,
including all expanded reference payloads. For longer traces, use native
--replay with the original peregrine-observations.jsonl first file.
"""
import argparse
from contextlib import contextmanager
import hashlib
import json
import math
import os
from pathlib import Path
import re
import stat
import sys

FILE_LIMIT = 32 * 1024 * 1024
RECORD_LIMIT = 2 * 1024 * 1024
COUNT_LIMIT = 20000
SEGMENT_LIMIT = 8
TOTAL_FILE_LIMIT = SEGMENT_LIMIT * FILE_LIMIT
TOTAL_COUNT_LIMIT = SEGMENT_LIMIT * COUNT_LIMIT
MANIFEST_LIMIT = 256 * 1024
MANIFEST_NAME = "peregrine-observations.manifest.json"
FIRST_FILE_NAME = "peregrine-observations.jsonl"
STORAGE_FIELDS = {"storage_version", "segment_manifest"}
REUSE_MINIMUM = 1024
CODEC = "previous_payload_v1"
FIELDS = ("frame", "snapshot")
STRUCTURE_LIMIT = 256 * 1024


class TraceError(ValueError):
    pass


def require(condition, reason):
    if not condition:
        raise TraceError(reason)


def integer(value):
    return type(value) is int and -(2**63) <= value < 2**63


def text(value):
    return isinstance(value, str) and len(value.encode("utf-16-le")) // 2 <= 32768


def valid_run(value):
    return text(value) and 0 < len(value.encode("utf-16-le")) // 2 <= 128


def storage_declaration(payload, first, version):
    declared = bool(STORAGE_FIELDS & payload.keys())
    if declared:
        require(first and version == 2 and integer(payload.get("storage_version")) and
                payload["storage_version"] == 1 and payload.get("segment_manifest") == MANIFEST_NAME,
                "invalid_storage_declaration")
    return declared


def check_json(value, depth=0):
    require(depth <= 256, "json_depth_or_cycle")
    if isinstance(value, dict):
        for key, child in value.items():
            require(text(key), "invalid_key")
            check_json(child, depth + 1)
    elif isinstance(value, list):
        for child in value:
            check_json(child, depth + 1)
    elif isinstance(value, str):
        require(text(value), "string_budget")
    else:
        require(value is None or type(value) is bool or
                (type(value) in (int, float) and math.isfinite(value)), "invalid_json_value")


def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"),
                      allow_nan=False).encode("utf-8")


def bounded(value):
    check_json(value)
    data = encoded(value)
    require(len(data) + 1 <= RECORD_LIMIT, "record_size_budget")
    return data


def codec_rejection(value):
    if isinstance(value, dict):
        if set(value) == {"complete", "reason"} and value["complete"] is False and text(value["reason"]):
            return True
        return any(codec_rejection(child) for child in value.values())
    return isinstance(value, list) and any(codec_rejection(child) for child in value)


def reusable(value, *, all_inline_sources=False):
    if not isinstance(value, dict) or value.get("complete") is not True or codec_rejection(value):
        return None
    data = bounded(value)
    return data if all_inline_sources or len(data) >= REUSE_MINIMUM else None


def structure_cost(value):
    """Conservative JSON cost shared with native, independent of rendering.

    A number has the same cost for 1 and 1.0. Optional slash/Unicode escapes
    also cannot change which inline record becomes the source of a reference.
    Stop at the budget/depth boundary; ineligible facts remain inline.
    """
    remaining = STRUCTURE_LIMIT

    def spend(count):
        nonlocal remaining
        if count > remaining:
            return False
        remaining -= count
        return True

    def visit(item, depth):
        if depth > 64:
            return False
        if isinstance(item, str):
            if not spend(2 + len(item.encode("utf-8"))):
                return False
            return all(spend(5 if ord(c) <= 31 else 1 if c in '\"\\\\/' else
                             3 if c in '\u2028\u2029' else 0) for c in item)
        if item is None:
            return spend(4)
        if type(item) is bool:
            return spend(5)
        if type(item) in (int, float):
            return math.isfinite(item) and abs(item) <= 9007199254740991 and spend(64)
        if isinstance(item, list):
            return spend(2 + max(len(item) - 1, 0)) and all(visit(v, depth + 1) for v in item)
        if isinstance(item, dict):
            return spend(2 + max(len(item) - 1, 0) + len(item)) and all(
                isinstance(k, str) and visit(k, depth + 1) and visit(v, depth + 1)
                for k, v in item.items())
        return False

    try:
        return STRUCTURE_LIMIT - remaining if visit(value, 0) else None
    except (UnicodeError, OverflowError, RecursionError):
        return None


def reusable_structure(value):
    # Transport stores opaque facts. Native snapshot/frame codecs separately
    # validate their semantics; storage reuse must never grant action authority.
    if not isinstance(value, dict) or codec_rejection(value):
        return None
    cost = structure_cost(value)
    return encoded(value) if cost is not None and cost >= REUSE_MINIMUM else None


class Decoder:
    """Retains two <=2MiB slots plus one <=256KiB slot; results own values."""

    def __init__(self):
        self.sequence = 0
        # Only the file adapter raises this after validating a manifest/header.
        self._count_limit = COUNT_LIMIT
        self.version = self.task = self.run = None
        self.ended = self.failed = False
        self.sources = {}
        self.structure_payloads = False
        self.peak_source_bytes = self.references = 0

    def decode(self, row):
        try:
            return self._decode(row)
        except (ValueError, TypeError, OverflowError, RecursionError):
            self.failed = True
            raise

    def _decode(self, row):
        require(not self.failed and not self.ended, "decoder_failed_or_record_after_footer")
        bounded(row)
        require(isinstance(row, dict) and isinstance(row.get("payload"), dict), "invalid_envelope")
        seq, version, kind, task = (row.get(k) for k in ("sequence", "trace_version", "kind", "task_id"))
        require(integer(seq) and seq == self.sequence + 1 and seq <= self._count_limit, "sequence_or_count_budget")
        require(integer(version) and version in (1, 2) and
                (self.version is None or version == self.version), "mixed_or_unsupported_version")
        require(text(task) and task and (self.task is None or task == self.task), "mixed_or_missing_task")
        require(text(kind) and kind, "invalid_kind")
        require(type(row.get("uptime")) in (int, float) and math.isfinite(row["uptime"]) and row["uptime"] >= 0,
                "invalid_uptime")
        p = row["payload"]
        first = self.sequence == 0
        require((kind == "trace_header") == first, "missing_or_duplicate_header")
        storage_declaration(p, first, version)
        declared_structure = "structure_payload_version" in p
        if declared_structure:
            require(first and version == 2 and integer(p["structure_payload_version"]) and
                    p["structure_payload_version"] == 1, "invalid_structure_payload_declaration")
        structures_enabled = declared_structure if first else self.structure_payloads
        if first:
            require(integer(p.get("trace_version")) and p["trace_version"] == version and p.get("taskID") == task,
                    "invalid_header")
        if version == 1:
            require(not ({"run_id", "payload_references", "structure_references"} & row.keys()) and "payload_codec" not in p,
                    "references_require_v2")
        else:
            keys = {"sequence", "trace_version", "task_id", "run_id", "kind", "uptime", "payload"}
            optional = {"payload_references", "structure_references"}
            require(keys <= set(row) <= keys | optional, "invalid_v2_envelope_keys")
            run = row.get("run_id")
            require(valid_run(run) and (first or run == self.run), "mixed_or_missing_run")
            if first:
                require(p.get("payload_codec") == CODEC, "unsupported_payload_codec")
            if kind == "trace_end":
                require(integer(p.get("trace_version")) and p["trace_version"] == 2, "invalid_footer_version")
        refs = row.get("payload_references", {})
        require(isinstance(refs, dict) and ("payload_references" not in row or 0 < len(refs) <= 2) and
                (not refs or (not first and kind != "trace_end")), "invalid_payload_references")
        logical = dict(p)
        for key, ref in refs.items():
            require(key in FIELDS and key not in p and isinstance(ref, dict) and
                    set(ref) == {"run_id", "sequence"}, "invalid_payload_reference")
            require(ref["run_id"] == row["run_id"] and integer(ref["sequence"]) and
                    0 < ref["sequence"] <= self.sequence, "cross_run_or_forward_reference")
            source = self.sources.get(key)
            require(source is not None and source[0] == ref["sequence"], "missing_or_stale_payload_source")
            logical[key] = json.loads(source[1])
        structure_refs = row.get("structure_references", {})
        require(isinstance(structure_refs, dict) and
                ("structure_references" not in row or
                 (structures_enabled and 0 < len(structure_refs) <= 2 and not first and kind != "trace_end")),
                "invalid_structure_references")
        for key, ref in structure_refs.items():
            require(key in FIELDS and key not in refs and isinstance(p.get(key), dict) and
                    p[key].get("complete") is True and "snapshotStructure" not in p[key] and
                    isinstance(ref, dict) and set(ref) == {"run_id", "sequence", "field"},
                    "invalid_structure_reference_parent_or_fields")
            source = self.sources.get("snapshotStructure")
            require(ref["run_id"] == row["run_id"] and integer(ref["sequence"]) and
                    0 < ref["sequence"] <= self.sequence and ref["field"] in FIELDS and
                    source is not None and (source[0], source[2]) == (ref["sequence"], ref["field"]),
                    "missing_cross_run_or_stale_structure_source")
            logical[key] = dict(p[key], snapshotStructure=json.loads(source[1]))
        expanded = dict(row, payload=logical)
        expanded.pop("payload_references", None)
        expanded.pop("structure_references", None)
        bounded(expanded)  # full v2 envelope, exactly as in the writer
        if version == 2:
            for key in FIELDS:
                # A reconstructed inline container has a bounded complete value.
                # A whole-frame reference remains ineligible as a new source.
                data = reusable(logical.get(key), all_inline_sources=structures_enabled) if key in p else None
                if data is not None:
                    self.sources[key] = (seq, data)
                if (structures_enabled and isinstance(p.get(key), dict) and
                        p[key].get("complete") is True and not codec_rejection(p[key])):
                    raw = reusable_structure(p[key].get("snapshotStructure"))
                    if raw is not None:
                        self.sources["snapshotStructure"] = (seq, raw, key)
            self.run = row["run_id"]
            self.structure_payloads = structures_enabled
            expanded.pop("run_id")
            expanded["trace_version"] = 1
            if first or kind == "trace_end":
                logical["trace_version"] = 1
            if first:
                logical.pop("payload_codec")
                for key in STORAGE_FIELDS:
                    logical.pop(key, None)
                logical.pop("structure_payload_version", None)
        self.sequence, self.version, self.task = seq, version, task
        self.ended = kind == "trace_end"
        self.references += len(refs) + len(structure_refs)
        self.peak_source_bytes = max(self.peak_source_bytes, sum(len(s[1]) for s in self.sources.values()))
        return expanded


def compact_record(row, sources, run_id, *, structure_payloads=False):
    """Offline v1->v2 repack. Caller commits pending sources AFTER writing.

    Does not synthesize a footer, change counts/markers or repair missing data.
    Useful for size audits; this is not evidence that the native writer ran.
    """
    require(row.get("trace_version") == 1 and "payload_references" not in row, "expected_v1_record")
    p = dict(row["payload"])
    if row["kind"] in ("trace_header", "trace_end"):
        p["trace_version"] = 2
    if row["kind"] == "trace_header":
        p["payload_codec"] = CODEC
        if structure_payloads:
            p["structure_payload_version"] = 1
    wire = dict(row, trace_version=2, run_id=run_id, payload=p)
    bounded(wire)  # validate the full original before looking up any reference
    refs, structure_refs, pending = {}, {}, {}
    for key in FIELDS:
        data = reusable(p.get(key), all_inline_sources=structure_payloads)
        if data is None:
            continue
        source = sources.get(key)
        if source is not None and len(data) >= REUSE_MINIMUM and source[1] == data:
            refs[key] = {"run_id": run_id, "sequence": source[0]}
            del p[key]
        else:
            pending[key] = (row["sequence"], data)
    if structure_payloads:
        for key in FIELDS:
            parent = p.get(key)
            if not isinstance(parent, dict) or parent.get("complete") is not True or codec_rejection(parent):
                continue
            raw = reusable_structure(parent.get("snapshotStructure"))
            if raw is not None:
                raw_source = sources.get("snapshotStructure")
                if raw_source is not None and raw_source[1] == raw:
                    structure_refs[key] = dict(run_id=run_id, sequence=raw_source[0], field=raw_source[2])
                    p[key] = dict(parent)
                    del p[key]["snapshotStructure"]
                else:
                    pending["snapshotStructure"] = (row["sequence"], raw, key)
    if refs:
        wire["payload_references"] = refs
    if structure_refs:
        wire["structure_references"] = structure_refs
    bounded(wire)
    return wire, pending


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "duplicate_json_key")
        result[key] = value
    return result


def manifest_present(path):
    """A dangling symlink is a present, damaged declaration, never legacy input."""
    try:
        path.lstat()
    except FileNotFoundError:
        return False
    return True


@contextmanager
def open_regular(path, limit, budget_reason):
    """Reject nonregular paths and bind validation to the opened file identity."""
    path = Path(path)
    before = path.lstat()
    require(stat.S_ISREG(before.st_mode), "non_regular_trace_file")
    require(0 < before.st_size <= limit, budget_reason)
    flags = os.O_RDONLY
    for name in ("O_CLOEXEC", "O_NOFOLLOW", "O_NONBLOCK", "O_BINARY"):
        flags |= getattr(os, name, 0)
    descriptor = os.open(path, flags)
    try:
        status = os.fstat(descriptor)
        require(stat.S_ISREG(status.st_mode), "non_regular_trace_file")
        require(0 < status.st_size <= limit, budget_reason)
        identity = (status.st_dev, status.st_ino)
        require((before.st_dev, before.st_ino) == identity, "trace_file_identity_changed")
        # Also inspect the path after opening: without O_NOFOLLOW a swapped
        # symlink can point at the original inode and pass the fstat comparison.
        after = path.lstat()
        require(stat.S_ISREG(after.st_mode), "non_regular_trace_file")
        require((after.st_dev, after.st_ino) == identity, "trace_file_identity_changed")
        # Keep ownership here so every rejection, parse error or generator close
        # closes the descriptor, including failures before constructing a stream.
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            yield stream, status.st_size
    finally:
        os.close(descriptor)


def load_manifest(path):
    """Validate bounded metadata only; segment files need not exist yet.

    Collectors may use the returned segment names as a fixed, ordered whitelist.
    Neither this function nor transport validation establishes semantic success.
    """
    path = Path(path)
    with open_regular(path, MANIFEST_LIMIT, "manifest_size_budget") as (stream, size):
        data = stream.read(size + 1)
    require(len(data) == size, "trace_file_changed_during_read")
    manifest = json.loads(data, object_pairs_hook=unique_object)
    keys = {"trace_storage_version", "task_id", "run_id", "complete", "records", "segments"}
    require(isinstance(manifest, dict) and set(manifest) == keys, "invalid_manifest_keys")
    require(integer(manifest["trace_storage_version"]) and manifest["trace_storage_version"] == 1,
            "unsupported_trace_storage_version")
    require(text(manifest["task_id"]) and manifest["task_id"] and valid_run(manifest["run_id"]),
            "invalid_manifest_task_or_run")
    require(type(manifest["complete"]) is bool, "invalid_manifest_complete")
    require(integer(manifest["records"]) and 0 < manifest["records"] <= TOTAL_COUNT_LIMIT,
            "manifest_count_budget")
    segments = manifest["segments"]
    require(isinstance(segments, list) and 0 < len(segments) <= SEGMENT_LIMIT, "manifest_segment_budget")
    keys = {"name", "bytes", "records", "first_sequence", "last_sequence", "sha256"}
    count = total_bytes = 0
    for index, segment in enumerate(segments, 1):
        require(isinstance(segment, dict) and set(segment) == keys, "invalid_manifest_segment_keys")
        expected = FIRST_FILE_NAME if index == 1 else f"peregrine-observations-{index:04d}.jsonl"
        require(segment["name"] == expected, "invalid_manifest_segment_name_or_order")
        require(integer(segment["bytes"]) and 0 < segment["bytes"] <= FILE_LIMIT, "manifest_segment_byte_budget")
        require(integer(segment["records"]) and 0 < segment["records"] <= COUNT_LIMIT,
                "manifest_segment_count_budget")
        first, last = segment["first_sequence"], segment["last_sequence"]
        require(integer(first) and integer(last) and first == count + 1 and
                last == count + segment["records"], "invalid_manifest_sequence_range")
        require(isinstance(segment["sha256"], str) and re.fullmatch(r"[0-9a-f]{64}", segment["sha256"]),
                "invalid_manifest_sha256")
        count += segment["records"]
        total_bytes += segment["bytes"]
    require(count == manifest["records"] and count <= TOTAL_COUNT_LIMIT, "manifest_total_count_budget")
    require(total_bytes <= TOTAL_FILE_LIMIT, "manifest_total_byte_budget")
    return manifest


def read_records(path):
    """Stream legacy or manifest-backed storage, validating through exhaustion.

    A single decoder preserves inline slots and all logical record ordering.
    The footer is withheld until hashes, actual counts and completion agree;
    callers must still consume the iterator fully and require semantic replay.
    Only the fixed first filename selects a sibling manifest; other filenames
    are legacy inputs and must not declare multipart storage in their header.
    """
    path = Path(path)
    manifest_path = path.with_name(MANIFEST_NAME)
    multipart = path.name == FIRST_FILE_NAME and manifest_present(manifest_path)
    manifest = load_manifest(manifest_path) if multipart else None
    segments = manifest["segments"] if manifest is not None else [{"name": path.name}]
    decoder = Decoder()
    total_bytes = 0
    footer = None
    for segment in segments:
        segment_path = path.parent / segment["name"]
        digest = hashlib.sha256()
        count = segment_bytes = 0
        first_sequence = decoder.sequence + 1
        with open_regular(segment_path, FILE_LIMIT, "file_size_budget") as (stream, size):
            if manifest is not None:
                require(size == segment["bytes"], "segment_size_mismatch")
            while True:
                # Read at most the descriptor's original byte count plus one
                # sentinel byte; detect growth without chasing an appended stream.
                line = stream.readline(min(RECORD_LIMIT + 1, size - segment_bytes + 1))
                if not line:
                    break
                segment_bytes += len(line)
                require(segment_bytes <= size, "trace_file_changed_during_read")
                total_bytes += len(line)
                count += 1
                require(segment_bytes <= FILE_LIMIT and total_bytes <=
                        (TOTAL_FILE_LIMIT if manifest is not None else FILE_LIMIT), "file_size_budget")
                require(count <= COUNT_LIMIT, "segment_count_budget")
                require(len(line) <= RECORD_LIMIT and line.endswith(b"\n") and line.strip(),
                        "partial_or_oversized_record")
                digest.update(line)
                row = json.loads(line, object_pairs_hook=unique_object)
                if decoder.sequence == 0:
                    require(isinstance(row, dict) and isinstance(row.get("payload"), dict), "invalid_envelope")
                    declared = storage_declaration(row["payload"], True, row.get("trace_version"))
                    require(declared == (manifest is not None), "missing_or_redundant_manifest")
                    if manifest is not None:
                        require(row.get("task_id") == manifest["task_id"] and row.get("run_id") == manifest["run_id"],
                                "manifest_header_identity_mismatch")
                        decoder._count_limit = TOTAL_COUNT_LIMIT
                logical = decoder.decode(row)
                if decoder.ended:
                    footer = logical
                else:
                    yield logical
        require(segment_bytes == size, "trace_file_changed_during_read")
        if manifest is not None:
            require(segment_bytes == segment["bytes"], "segment_size_mismatch")
            require(count == segment["records"] and first_sequence == segment["first_sequence"] and
                    decoder.sequence == segment["last_sequence"], "segment_count_or_sequence_mismatch")
            require(digest.hexdigest() == segment["sha256"], "segment_sha256_mismatch")
    require(decoder.ended, "missing_footer")
    if manifest is not None:
        require(decoder.sequence == manifest["records"], "manifest_total_count_mismatch")
        complete = footer["payload"].get("complete")
        require(type(complete) is bool and complete is manifest["complete"], "manifest_footer_complete_mismatch")
    yield footer


def require_complete(records):
    """Integrity precondition only. Business decisions require semantic replay."""
    count = 0
    footer = None
    for row in records:
        count += 1
        require(row["kind"] not in ("gap", "capture_failure") and not codec_rejection(row["payload"]),
                "gap_capture_failure_or_codec_rejection")
        if row["kind"] == "trace_end":
            footer = row["payload"]
    require(footer is not None and footer.get("complete") is True and
            integer(footer.get("rejected_records", 0)) and footer.get("rejected_records", 0) == 0,
            "missing_or_incomplete_footer")
    return count


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    parser.add_argument("--output", type=Path, help="expanded legacy v1 JSONL; at most 32 MiB and 20000 records; "
                        "never overwrite. For longer traces use native --replay with the original "
                        "peregrine-observations.jsonl first file")
    args = parser.parse_args()
    # A failed validation must not leave a pass-looking expanded artifact.
    try:
        stream = None
        output_limit = FILE_LIMIT
        if args.output:
            require(args.output.resolve() != args.trace.resolve(), "refuse_input_overwrite")
            stream = args.output.open("xb")
        try:
            def expand():
                written = exported = 0
                for row in read_records(args.trace):
                    if stream:
                        exported += 1
                        require(exported <= COUNT_LIMIT, "expanded_output_count_budget")
                        line = encoded(row) + b"\n"
                        written += len(line)
                        require(written <= output_limit, "expanded_output_size_budget")
                        stream.write(line)
                    yield row
            count = require_complete(expand())
        except BaseException:
            if stream:
                stream.close()
                args.output.unlink()
            raise
        finally:
            if stream:
                stream.close()
        report = {"transport_integrity": True, "records": count, "semantic_replay_required": True}
        if args.output:
            report["expanded_output_byte_limit"] = output_limit
            report["expanded_output_record_limit"] = COUNT_LIMIT
        print(json.dumps(report))
        return 0
    except (ValueError, OSError, TypeError, RecursionError) as error:
        report = {"transport_integrity": False, "error": str(error)}
        if str(error) in ("expanded_output_size_budget", "expanded_output_count_budget"):
            report["hint"] = ("Legacy --output is limited to 32 MiB and 20000 records; "
                              "use native --replay with the original peregrine-observations.jsonl first file")
        print(json.dumps(report))
        return 1


if __name__ == "__main__":
    sys.exit(main())
