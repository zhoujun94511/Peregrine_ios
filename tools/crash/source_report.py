"""Offline, versioned source diagnostics. No inference from text logs or actions."""
import collections
import html
import json
import math
import os
import re
from datetime import datetime, timezone


SOURCES = ("stub", "snapshot", "corrected", "screenshot", "snapshot-outside", "unknown")
READ_STATES = ("available", "tree_unavailable", "tree_empty", "parsed_empty", "capture_failed")
PROBE_STATES = ("valid", "absent", "invalid", "not_applicable")
SELECTION_REASONS = ("port_disabled", "probe_failed", "ownership_unavailable",
                     "ownership_mismatch", "verified", "tree_probe_lost",
                     "reprobed_after_restart", "restart_reprobe_failed", "reconnected")
COUNTS = ("target", "blocked", "unknown")
PROBE_COUNTS = ("requests", "attempts", "hit_test_calls", *COUNTS)
VISIBILITY_COUNTS = ("unknown", "not_present", "invalid")
VISIBILITY_BASES = ("public_snapshot", "uikit_hierarchy", "pixels", "legacy")
TREE_REASONS = ("node_object", "elem_info", "rect", "visibility", "geometry", "hit_test", "children")
TREE_FIELDS = ("version", "scope", "status", "rejected_subtrees", "reasons")
CAPTURE_FIELDS = ("attempted_source", "hierarchy_status", "nodes_reused", "node_origin_observation_id")
OBS_FIELDS = ("event_type", "diagnostics_version", "task_id", "observation_id", "stage",
              "source", "read_status", "duration_ms", "point_nodes", "capability",
              "source_probe_status", "source_probe", "visibility_nodes", "tree_integrity", *CAPTURE_FIELDS)


def _nonempty(value):
    return isinstance(value, str) and bool(value.strip())


def _count(value, maximum=None):
    return type(value) is int and value >= 0 and (maximum is None or value <= maximum)


def _version(value):
    return type(value) is int and value == 1


def _duration(value):
    try:
        return type(value) in (int, float) and value >= 0 and math.isfinite(value)
    except OverflowError:
        return False


def _subset(value, keys):
    return {key: value[key] for key in keys if key in value} if isinstance(value, dict) else value


def _observation_fields(event):
    """Ignore envelope clocks/sequence and extension fields when comparing evidence."""
    result = _subset(event, OBS_FIELDS)
    if "point_nodes" in result:
        result["point_nodes"] = _subset(result["point_nodes"], COUNTS)
    if "source_probe" in result:
        if result["source_probe"] is None and result.get("source_probe_status") != "valid":
            del result["source_probe"]
        else:
            result["source_probe"] = _subset(result["source_probe"], ("version", "scope", *PROBE_COUNTS, "unknown_reasons"))
    if "visibility_nodes" in result:
        nodes = _subset(result["visibility_nodes"], ("version", "scope", *VISIBILITY_COUNTS, "basis"))
        if isinstance(nodes, dict) and "basis" in nodes:
            nodes["basis"] = _subset(nodes["basis"], VISIBILITY_BASES)
        result["visibility_nodes"] = nodes
    return result


def _visibility_error(nodes):
    if not isinstance(nodes, dict) or not _version(nodes.get("version")):
        return "visibility_nodes.version 缺失、非法或不支持"
    if nodes.get("scope") != "semantic_interactive_nodes":
        return "visibility_nodes.scope 非法"
    if not all(_count(nodes.get(key)) for key in VISIBILITY_COUNTS):
        return "visibility_nodes 计数须为非负整数（非 bool）"
    basis = nodes.get("basis")
    if not isinstance(basis, dict) or not all(_count(basis.get(key)) for key in VISIBILITY_BASES):
        return "visibility_nodes.basis 缺失或非法（须为非负整数，非 bool）"
    if sum(basis.values()) != sum(nodes[key] for key in VISIBILITY_COUNTS):
        return "visibility_nodes.basis 合计须等于 unknown + not_present + invalid"
    return None


def _tree_integrity_error(fields):
    # Preserve the full object until validation: extra fields are invalid, not extensions.
    if not isinstance(fields, dict) or set(fields) != set(TREE_FIELDS):
        return "tree_integrity 字段须精确匹配白名单"
    if not _version(fields["version"]) or fields["scope"] != "parsed_tree":
        return "tree_integrity.version / scope 非法"
    if fields["status"] not in ("valid", "invalid") or not _count(fields["rejected_subtrees"], 1000000000):
        return "tree_integrity.status / rejected_subtrees 非法"
    reasons = fields["reasons"]
    if (not isinstance(reasons, dict) or any(key not in TREE_REASONS or
            not _count(value, 1000000000) or value == 0 for key, value in reasons.items()) or
            sum(reasons.values()) != fields["rejected_subtrees"]):
        return "tree_integrity.reasons 键、正整数计数或合计非法"
    if (fields["status"] == "valid") != (fields["rejected_subtrees"] == 0):
        return "tree_integrity.status 与拒绝计数矛盾"
    return None


def _probe_error(probe):
    if not isinstance(probe, dict) or not _version(probe.get("version")):
        return "source_probe.version 缺失、非法或不支持"
    if probe.get("scope") != "eligible_probe_requests":
        return "source_probe.scope 非法"
    if not all(_count(probe.get(key), 1000000000) for key in PROBE_COUNTS):
        return "source_probe 计数须为 0..1e9 整数（非 bool）"
    known = probe["target"] + probe["blocked"]
    if (known + probe["unknown"] != probe["requests"] or
            not probe["hit_test_calls"] <= probe["attempts"] <= min(probe["requests"], 128) or
            known > probe["hit_test_calls"]):
        return "source_probe 分母、调用数或预算约束非法"
    reasons = probe.get("unknown_reasons")
    if (not isinstance(reasons, dict) or len(reasons) > 64 or
            any(not isinstance(key, str) or re.fullmatch(r"[a-z_0-9]{1,64}", key) is None or
                not _count(value, 1000000000) for key, value in reasons.items()) or
            sum(reasons.values()) != probe["unknown"]):
        return "source_probe.unknown_reasons 键、计数或合计非法"
    return None


def _observation_error(event):
    if not _version(event.get("diagnostics_version")):
        return "diagnostics_version 缺失、非法或不支持"
    if not all(_nonempty(event.get(key)) for key in ("task_id", "observation_id")):
        return "task_id / observation_id 缺失或非法"
    if event.get("stage") != "capture_end":
        return "stage 缺失或不支持"
    if event.get("source") not in SOURCES or event.get("read_status") not in READ_STATES:
        return "source / read_status 缺失或不支持"
    if not _duration(event.get("duration_ms")):
        return "duration_ms 缺失或非法（不补零）"
    nodes = event.get("point_nodes")
    if not isinstance(nodes, dict) or not all(_count(nodes.get(key)) for key in COUNTS):
        return "point_nodes 缺失或非法（须为非负整数，非 bool）"
    status = event.get("source_probe_status")
    if status not in PROBE_STATES:
        return "source_probe_status 缺失或不支持"
    if (event["source"] == "stub" and status == "not_applicable" or
            event["source"] != "stub" and status != "not_applicable"):
        return "source 与 source_probe_status 矛盾（仅 Stub 可有 valid / absent / invalid）"
    if status != "valid" and event.get("source_probe") is not None:
        return "非 valid 状态携带 source_probe，诊断矛盾"
    for field, allowed in (("attempted_source", ("stub", "snapshot", "combined", "screenshot")),
                           ("hierarchy_status", ("not_attempted", "failed", "unavailable", "available"))):
        if field in event and event[field] not in allowed:
            return field + " 非法"
    if "nodes_reused" in event and type(event["nodes_reused"]) is not bool:
        return "nodes_reused 非法（须为 bool）"
    origin = event.get("node_origin_observation_id")
    if origin is not None and not _nonempty(origin):
        return "node_origin_observation_id 非法"
    if event.get("nodes_reused") is False and origin is not None and origin != event["observation_id"]:
        return "nodes_reused=false 与来源观察 ID 矛盾"
    if "visibility_nodes" in event:
        error = _visibility_error(event["visibility_nodes"])
        if error:
            return error
    if "tree_integrity" in event:
        error = _tree_integrity_error(event["tree_integrity"])
        if error:
            return error
        if event["tree_integrity"]["status"] == "invalid" and event["read_status"] != "capture_failed":
            return "tree_integrity invalid 须标记 read_status=capture_failed"
    capability = "source_point_probe" if status == "valid" or nodes["target"] + nodes["blocked"] > 0 else "point_probe_not_reported"
    if event.get("capability") != capability:
        return "capability 缺失或与证据不一致"
    if status == "valid":
        return _probe_error(event.get("source_probe"))
    return None


def _selection(event):
    if not _version(event.get("diagnostics_version")):
        return None, "source_selection.diagnostics_version 缺失、非法或不支持"
    if not _nonempty(event.get("task_id")) or event.get("selection_reason") not in SELECTION_REASONS:
        return None, "source_selection task_id / selection_reason 非法"
    if any(type(event.get(key)) is not bool for key in ("stub_alive", "port_enabled")):
        return None, "source_selection stub_alive / port_enabled 须为 bool"
    reason = event["selection_reason"]
    alive_reasons = ("verified", "reprobed_after_restart", "reconnected")
    if (event["port_enabled"], event["stub_alive"]) != (reason != "port_disabled", reason in alive_reasons):
        return None, "source_selection selection_reason 与 port_enabled / stub_alive 矛盾"
    result = _subset(event, ("event_type", "diagnostics_version", "task_id", "selection_reason", "stub_alive", "port_enabled"))
    if "capabilities" in event:
        capabilities = event["capabilities"]
        if not isinstance(capabilities, dict):
            return None, "source_selection.capabilities 须为字典"
        supported = _subset(capabilities, ("hit_test_version", "diagnostics_version"))
        if any(not _version(value) for value in supported.values()):
            return None, "source_selection.capabilities 版本非法或不支持"
        result["capabilities"] = supported
    return result, None


def _json_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate JSON key")
        result[key] = value
    return result


def _reject_constant(value):
    raise ValueError("non-finite JSON number")


def _aggregate(observations):
    if not observations:
        return None
    result = {"stage": "capture_end", "observations": len(observations),
              "point_nodes": {key: sum(e["point_nodes"][key] for e in observations) for key in COUNTS}}
    result["point_nodes_total"] = sum(result["point_nodes"].values())
    for field in ("source", "read_status", "capability", "source_probe_status"):
        result[field + "_counts"] = dict(sorted(collections.Counter(e[field] for e in observations).items()))
    for field in ("attempted_source", "hierarchy_status"):
        result[field + "_counts"] = dict(sorted(collections.Counter(e.get(field, "unknown") for e in observations).items()))
    provenance = collections.Counter()
    reused = collections.Counter()
    for event in observations:
        reused["unknown" if "nodes_reused" not in event else "true" if event["nodes_reused"] else "false"] += 1
        if "nodes_reused" not in event:
            provenance["unknown"] += 1
        elif event["nodes_reused"]:
            provenance["reused" if event.get("node_origin_observation_id") is not None else "reused_origin_unknown"] += 1
        elif "node_origin_observation_id" not in event:
            provenance["unknown"] += 1
        elif event["node_origin_observation_id"] is None:
            provenance["no_origin"] += 1
        else:
            provenance["current"] += 1
    result["node_provenance_counts"] = dict(sorted(provenance.items()))
    result["nodes_reused_counts"] = dict(sorted(reused.items()))
    # Optional evidence is summed only over accepted captures that reported it.
    # Legacy omissions must never become measured zero nodes or legacy basis.
    visibility = [e["visibility_nodes"] for e in observations if "visibility_nodes" in e]
    result["visibility_reported_captures"] = len(visibility)
    result["visibility_unreported_captures"] = len(observations) - len(visibility)
    result["visibility_status"] = ("unreported" if not visibility else
                                   "partial" if result["visibility_unreported_captures"] else "reported")
    result["visibility_nodes"] = None
    if visibility:
        result["visibility_nodes"] = {"version": 1, "scope": "semantic_interactive_nodes",
                                      **{key: sum(v[key] for v in visibility) for key in VISIBILITY_COUNTS},
                                      "basis": {key: sum(v["basis"][key] for v in visibility) for key in VISIBILITY_BASES}}
    integrity = [e["tree_integrity"] for e in observations if "tree_integrity" in e]
    unreported = len(observations) - len(integrity)
    result["tree_integrity_reported_captures"] = len(integrity)
    result["tree_integrity_unreported_captures"] = unreported
    result["tree_integrity_status"] = "unreported" if not integrity else "partial" if unreported else "reported"
    result["tree_integrity_status_counts"] = {
        "valid": sum(v["status"] == "valid" for v in integrity),
        "invalid": sum(v["status"] == "invalid" for v in integrity), "unreported": unreported}
    result["tree_integrity"] = None
    if integrity:
        reasons = collections.Counter()
        for fields in integrity:
            reasons.update(fields["reasons"])
        result["tree_integrity"] = {"version": 1, "scope": "parsed_tree",
                                    "rejected_subtrees": sum(v["rejected_subtrees"] for v in integrity),
                                    "reasons": dict(sorted(reasons.items()))}
    try:
        result["duration_ms_total"] = math.fsum(e["duration_ms"] for e in observations)
    except OverflowError:
        result["duration_ms_total"] = None  # Finite inputs can still overflow a sum.
    probes = [e["source_probe"] for e in observations if e["source_probe_status"] == "valid"]
    result["probe_observations"] = len(probes)
    result["source_probe"] = None
    if probes:
        reasons = collections.Counter()
        for probe in probes:
            reasons.update(probe["unknown_reasons"])
        result["source_probe"] = {"version": 1, "scope": "eligible_probe_requests",
                                  **{key: sum(p[key] for p in probes) for key in PROBE_COUNTS},
                                  "unknown_reasons": dict(sorted(reasons.items()))}
    return result


def _aware_time(value):
    try:
        if isinstance(value, str):
            value = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if not isinstance(value, datetime) or value.utcoffset() is None or not math.isfinite(value.timestamp()):
            return None
        return value.astimezone(timezone.utc)
    except (ValueError, TypeError, OverflowError, OSError):
        return None


def _expected_context(value):
    if not isinstance(value, dict) or not _nonempty(value.get("bundle_id")):
        return None, None, "expected_run.bundle_id 缺失或非法"
    since, until = (_aware_time(value.get(key)) for key in ("since", "until"))
    if since is None or until is None or since > until:
        return None, None, "expected_run 时间须为 aware、finite 且 since <= until"
    return {"bundle_id": value["bundle_id"], "since": since.isoformat(), "until": until.isoformat()}, (since, until), None


def _start_context(event, line):
    moment = _aware_time(event.get("timestamp"))
    bundle = event.get("result")
    valid = moment is not None and _nonempty(bundle)
    fields = {"timestamp": moment.isoformat(), "result": bundle} if valid else _subset(event, ("timestamp", "result"))
    return {"line": line, "valid": valid, "moment": moment, "bundle_id": bundle,
            "key": json.dumps(fields, sort_keys=True, ensure_ascii=False)}


def _associate(result, tasks, starts, window):
    """Associate semantic evidence only; never treat association failures as bad diagnostics."""
    stats, association = result["statistics"], result["association"]
    supplied = association["context_status"] != "not_provided"
    matched = set()
    for task, state in tasks.items():
        records = starts.get(task, [])
        distinct = {record["key"] for record in records}
        stats["association_duplicate_task_starts"] += len(records) - len(distinct)
        if len(distinct) > 1:
            stats["association_conflicting_task_starts"] += 1
        reason = "no_expected_run"
        if supplied:
            if window is None:
                reason = "invalid_expected_run"
            elif not records:
                reason = "missing_task_start"
            elif len(distinct) != 1:
                reason = "conflicting_task_start"
            elif not all(record["valid"] for record in records):
                reason = "invalid_task_start"
            elif records[0]["bundle_id"] != association["expected_run"]["bundle_id"]:
                reason = "bundle_mismatch"
            elif not window[0] <= records[0]["moment"] <= window[1]:
                reason = "outside_window"
            else:
                reason = "matched"
                matched.add(task)
        state["association"] = {"status": "matched" if reason == "matched" else "association_unverified",
                                "reason": reason, "task_start_lines": [record["line"] for record in records]}
    association["matched_tasks"] = sorted(matched)
    association["excluded_tasks"] = sorted(set(tasks) - matched) if supplied else []
    stats["association_matched_tasks"] = len(matched)
    stats["association_excluded_tasks"] = len(association["excluded_tasks"])
    stats["association_unverified_tasks"] = len(tasks) - len(matched)
    stats["semantic_valid_observations"] = len(result["observations"])
    stats["semantic_valid_source_selections"] = len(result["source_selections"])
    if supplied:
        for field, metric in (("observations", "association_excluded_observations"),
                              ("source_selections", "association_excluded_source_selections")):
            accepted = [event for event in result[field] if event["task_id"] in matched]
            stats[metric] = len(result[field]) - len(accepted)
            result[field] = accepted
    else:
        stats["association_unverified_observations"] = len(result["observations"])
        stats["association_unverified_source_selections"] = len(result["source_selections"])
    if matched:
        association["status"] = "partial" if association["excluded_tasks"] else "matched"
    stats["valid_source_selections"] = len(result["source_selections"])
    return matched if supplied else set(tasks)


def read_source_events(path, expected_run=None):
    """Read only the explicitly supplied JSONL. Null aggregates mean uncollected.

    Counts of invalid lines, duplicates, and conflicts overlap; excluded_observations
    is the total observation-line count minus accepted unique observations.
    expected_run gates both observation and selection aggregation by a unique,
    consistent task_start (timestamp/result). Without it, evidence is explicitly
    unverified and is retained for offline use. Paths never establish run identity.
    task_end is a marker, never proof of successful or complete execution.
    """
    stats = dict.fromkeys(("lines", "blank_lines", "json_events", "other_events", "malformed_lines",
                           "observation_events", "invalid_observations", "valid_observations",
                           "excluded_observations", "duplicates", "conflict_keys", "conflict_events",
                           "valid_source_selections", "invalid_source_selections", "valid_events",
                           "semantic_valid_observations", "semantic_valid_source_selections",
                           "association_excluded_observations", "association_excluded_source_selections",
                           "association_unverified_observations", "association_unverified_source_selections",
                           "association_matched_tasks", "association_excluded_tasks", "association_unverified_tasks",
                           "association_task_start_events", "association_invalid_task_starts",
                           "association_duplicate_task_starts", "association_conflicting_task_starts"), 0)
    context, window, context_error = _expected_context(expected_run) if expected_run is not None else (None, None, None)
    result = dict(diagnostics_version=1, path=os.fsdecode(path) if path else None,
                  input_status="not_provided", status="not_collected", statistics=stats,
                  observations=[], source_selections=[], conflicts=[], issues=[], tasks=[],
                  completeness={"status": "not_confirmed", "task_end_missing": []}, aggregate=None,
                  association={"status": "association_unverified", "expected_run": context,
                               "context_status": "not_provided" if expected_run is None else "invalid" if context_error else "valid",
                               "context_error": context_error, "matched_tasks": [], "excluded_tasks": []})
    if not path:
        return result
    try:
        handle = open(path, "rb")
    except OSError as exc:
        result["input_status"] = "missing" if isinstance(exc, FileNotFoundError) else "unreadable"
        result["issues"].append({"line": None, "reason": "事件文件不可读：" + type(exc).__name__})
        return result
    groups = {}
    tasks = {}
    starts = {}

    def issue(line, reason):
        result["issues"].append({"line": line, "reason": reason})

    try:
        with handle:
            for number, raw in enumerate(handle, 1):
                stats["lines"] += 1
                if not raw.strip():
                    stats["blank_lines"] += 1
                    continue
                try:
                    event = json.loads(raw.decode("utf-8"), object_pairs_hook=_json_object, parse_constant=_reject_constant)
                    if not isinstance(event, dict):
                        raise ValueError("JSON event must be an object")
                except (ValueError, UnicodeError, RecursionError):
                    stats["malformed_lines"] += 1
                    issue(number, "JSON 行非法或截断；未作为诊断事件解析")
                    continue
                stats["json_events"] += 1
                kind = event.get("event_type")
                task = event.get("task_id")
                if kind == "task_start":
                    stats["association_task_start_events"] += 1
                    start = _start_context(event, number)
                    if not start["valid"] or not _nonempty(task):
                        stats["association_invalid_task_starts"] += 1
                    if _nonempty(task):
                        starts.setdefault(task, []).append(start)
                if _nonempty(task):
                    state = tasks.setdefault(task, {"task_id": task, "task_start_recorded": False, "task_end_recorded": False})
                    if kind in ("task_start", "task_end"):
                        state[kind + "_recorded"] = True
                    if kind == "task_end":
                        for key in ("result", "end_reason"):
                            value = event.get(key)
                            if isinstance(value, str) and value:
                                state["task_end_" + key if key == "result" else key] = value
                if kind == "source_selection":
                    selected, error = _selection(event)
                    if error:
                        stats["invalid_source_selections"] += 1
                        issue(number, error)
                    else:
                        stats["valid_source_selections"] += 1
                        result["source_selections"].append(selected)
                    continue
                if kind != "observation_source":
                    stats["other_events"] += 1
                    continue
                stats["observation_events"] += 1
                event = _observation_fields(event)
                error = _observation_error(event)
                if error:
                    stats["invalid_observations"] += 1
                    issue(number, error)
                if all(_nonempty(event.get(key)) for key in ("task_id", "observation_id", "stage")):
                    key = tuple(event[field] for field in ("task_id", "observation_id", "stage"))
                    fingerprint = json.dumps(event, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
                    entry = groups.get(key)
                    if entry is None:
                        groups[key] = {
                            "fingerprints": {fingerprint},
                            "event": event,
                            "error": error,
                            "first_line": number,
                            "lines": [number],
                            "count": 1,
                        }
                    else:
                        entry["count"] += 1
                        entry["fingerprints"].add(fingerprint)
                        entry["lines"].append(number)
                        if len(entry["fingerprints"]) > 1:
                            entry["event"] = None
    except OSError as exc:
        result["input_status"] = "read_error"
        issue(None, "事件文件读取中断：" + type(exc).__name__)

    for key, entry in groups.items():
        fingerprints = entry["fingerprints"]
        stats["duplicates"] += entry["count"] - len(fingerprints)
        if len(fingerprints) > 1:
            stats["conflict_keys"] += 1
            stats["conflict_events"] += entry["count"]
            result["conflicts"].append(dict(zip(("task_id", "observation_id", "stage"), key),
                                            lines=entry["lines"]))
            issue(entry["first_line"], "同 task_id + observation_id + stage 内容冲突；整组排除")
        elif entry["error"] is None and entry["event"] is not None:
            result["observations"].append(entry["event"])
    completion_tasks = _associate(result, tasks, starts, window)
    stats["valid_observations"] = len(result["observations"])
    stats["excluded_observations"] = stats["observation_events"] - stats["valid_observations"]
    stats["valid_events"] = stats["valid_observations"] + stats["valid_source_selections"]
    result["aggregate"] = _aggregate(result["observations"])
    result["tasks"] = [tasks[key] for key in sorted(tasks)]
    missing = [key for key in sorted(completion_tasks) if not tasks[key]["task_end_recorded"]]
    result["completeness"]["task_end_missing"] = missing
    if completion_tasks and not missing:
        result["completeness"]["status"] = "task_end_recorded_with_gaps" if result["issues"] else "task_end_recorded"
    if result["input_status"] != "read_error":
        result["input_status"] = "read" if stats["lines"] > stats["blank_lines"] else "empty"
    if stats["valid_observations"]:
        result["status"] = "partial" if result["issues"] or stats["association_excluded_tasks"] else "available"
    elif stats["association_excluded_observations"] or stats["association_excluded_source_selections"]:
        result["status"] = "association_unverified"
    elif stats["observation_events"]:
        result["status"] = "invalid"
    return result


def _cell(value):
    """Escape HTML and Markdown syntax, and keep each table cell on one line."""
    text = html.escape(" ".join(str(value).splitlines()), quote=True)
    return re.sub(r"([\\`*_{\[\]}()!|~])", r"\\\1", text)


def source_diagnostic_rows(diagnostics):
    """Chinese report section for data produced by read_source_events."""
    stats = diagnostics["statistics"]
    labels = {"not_collected": "未采集", "invalid": "诊断无效", "partial": "部分有效", "available": "有效诊断已采集",
              "association_unverified": "association_unverified（未核实为本轮，聚合未采集）"}
    lines = ["## 采集来源诊断", "",
             "diagnostics_version=1；阶段 capture_end，非最终候选或步数。unknown 不代表可见或可达。",
             "节点分母来自 PGHitTestEvidence.countsInNodes：对 PGStepScreen 当前 nodes 展平后，按 clickable || interactive || scrollable 计数，未执行 PGActionFilter。"
             "受保护页面也可能有语义可交互节点；这些计数不代表最终候选、动作或已确认可见节点。",
             "probe 分母为 Stub 的 eligible_probe_requests（eligible source 请求），仅汇总已标准化且 source_probe_status=valid 的记录。"
             "来源请求与 Runner 节点的阶段、过滤口径不同，两种分母只分列，不计算合并比率。",
             "计量脚注：source_probe 汇总仅为各有效观察所返回计数之和。get_ui_tree 会合并等待请求（coalesce waiters），"
             "同一次来源构建的计数可能返回给多个 client；当前诊断没有 source-build UUID。不同 capture / observation ID "
             "不能证明来源构建独立，因此该汇总不能视为全进程去重后的实际 UIKit 调用总数。",
             "可选采集字段缺失时保持 unknown，不补 false；缓存复用不代表 fresh 采集。"
             "节点来源 current / reused / reused_origin_unknown / no_origin / unknown 分列；"
             "reused_origin_unknown 表示已知复用但原 ID 未知，仍计入 nodes_reused=true；未记录 nodes_reused 时，不根据 origin 猜测。",
             "visibility_nodes 分母为 semantic_interactive_nodes：当前语义树仅按 clickable || interactive || scrollable 计数。"
             "各 capture_end 重复观察累计，不是独立控件，不代表覆盖率。unknown 不等于无遮挡；basis 只说明来源能力，"
             "不证明无遮挡或可达。旧记录缺字段不补零，也不推定为 legacy 节点；混合记录仅汇总已报告部分并标为 partial。",
             "状态：%s；输入：%s。缺失数据不补零。" % (labels[diagnostics["status"]], _cell(diagnostics["input_status"])),
             "输入路径：%s" % _cell(diagnostics["path"] or "未提供"), ""]
    association = diagnostics["association"]
    lines += ["运行关联：%s。不可凭文件路径认定本轮；无 expected_run 的离线显式文件保留有效诊断，但关联未核实。" % _cell(association["status"]),
              "仅 task_start 的唯一一致目标 bundle 和时间落入闭区间 [since, until]，才进入有上下文的本轮聚合；不调整时钟边界。", ""]
    if association["context_error"]:
        lines += [_cell(association["context_error"]), ""]
    completion = diagnostics["completeness"]["status"]
    lines += [("task_end 已记录" if completion != "not_confirmed" else "未确认完成：缺少全部任务的 task_end 记录") +
              "；不证明日志完整或运行成功。" + ("存在解析或诊断缺口。" if completion.endswith("with_gaps") else ""), "",
              "| 校验项目 | 计数 |", "| --- | --- |"]
    for key, label in (("observation_events", "来源事件行"), ("valid_observations", "有效唯一观察"),
                       ("excluded_observations", "排除来源事件行（含重复/冲突/关联）"), ("invalid_observations", "无效来源事件行"),
                       ("duplicates", "重复行"), ("conflict_keys", "冲突键"), ("conflict_events", "冲突事件行"),
                       ("malformed_lines", "非法或截断 JSON 行"), ("valid_source_selections", "有效来源选择事件"),
                       ("invalid_source_selections", "无效来源选择事件")):
        lines.append("| %s | %d |" % (label, stats[key]))
    for key, label in (("semantic_valid_observations", "关联前语义有效唯一观察"),
                       ("association_excluded_observations", "运行关联排除观察（独立于语义非法）"),
                       ("association_excluded_source_selections", "运行关联排除来源选择"),
                       ("association_unverified_observations", "离线保留但关联未核实观察"),
                       ("association_duplicate_task_starts", "一致重复 task_start"),
                       ("association_conflicting_task_starts", "上下文冲突 task_id 数")):
        lines.append("| %s | %d |" % (label, stats[key]))
    lines += ["", "排除总数=来源事件行−有效唯一观察，含运行关联排除；语义无效、重复与冲突分项可能重叠，不能相加。", ""]
    aggregate = diagnostics["aggregate"]
    if aggregate is not None:
        lines += ["| capture_end 节点计量 | 数量 |", "| --- | --- |",
                  "| 节点分母 | %d |" % aggregate["point_nodes_total"]]
        lines += ["| point_nodes.%s | %d |" % (key, aggregate["point_nodes"][key]) for key in COUNTS]
        duration = aggregate["duration_ms_total"]
        lines += ["| 采集累计耗时（ms） | %s |" % (duration if duration is not None else "汇总溢出，未记录"), ""]
        lines += ["visibility 报告状态：%s。" % aggregate["visibility_status"], "",
                  "| visibility 采集记录 | capture 数 |", "| --- | --- |",
                  "| visibility_reported_captures | %d |" % aggregate["visibility_reported_captures"],
                  "| visibility_unreported_captures | %d |" % aggregate["visibility_unreported_captures"], ""]
        lines += ["tree_integrity 报告状态：%s；独立 version=1 / scope=parsed_tree。" % aggregate["tree_integrity_status"],
                  "仅计量解析拒绝子树次数，不是丢失后代数；reported 表示字段合法，不证明可动作或完整 UIKit。"
                  "旧缺失为 unreported / unknown，不补 valid 或拒绝计数零；partial 仅汇总已报告部分。", "",
                  "| tree_integrity 采集记录 | capture 数 |", "| --- | --- |",
                  "| tree_integrity_reported_captures | %d |" % aggregate["tree_integrity_reported_captures"],
                  "| tree_integrity_unreported_captures | %d |" % aggregate["tree_integrity_unreported_captures"]]
        lines += ["| %s | %d |" % (key, value) for key, value in aggregate["tree_integrity_status_counts"].items()]
        integrity = aggregate["tree_integrity"]
        if integrity is None:
            lines += ["", "tree_integrity 未报告，拒绝计数及原因汇总为 null / unknown。", ""]
        else:
            lines += ["", "| tree_integrity 已报告拒绝子树 | 数量 |", "| --- | --- |",
                      "| rejected_subtrees | %d |" % integrity["rejected_subtrees"]]
            lines += ["| %s | %d |" % (key, value) for key, value in integrity["reasons"].items()]
            lines += [""]
        visibility = aggregate["visibility_nodes"]
        if visibility is None:
            lines += ["visibility_nodes 未报告：全部有效 capture 缺少该字段，汇总为 null，缺失不补零。", ""]
        else:
            lines += ["以下仅汇总已报告部分；未报告 capture 不进入 visibility_nodes 节点或 basis 合计。", "",
                      "| visibility_nodes（semantic_interactive_nodes） | 节点累计数 |", "| --- | --- |"]
            lines += ["| visibility_nodes.%s | %d |" % (key, visibility[key]) for key in VISIBILITY_COUNTS]
            lines += ["| visibility_nodes.basis.%s | %d |" % (key, visibility["basis"][key]) for key in VISIBILITY_BASES]
            lines.append("")
        for field, label in (("source", "来源"), ("read_status", "读取状态"), ("capability", "能力证据"), ("source_probe_status", "probe 状态"),
                             ("attempted_source", "attempted_source（尝试来源）"), ("hierarchy_status", "hierarchy_status（层级读取状态）"),
                             ("nodes_reused", "nodes_reused（复用标记；含原 ID 未知）"),
                             ("node_provenance", "节点来源（缓存口径）")):
            lines += ["| %s | 观察数 |" % label, "| --- | --- |"]
            lines += ["| %s | %d |" % (_cell(key), value) for key, value in aggregate[field + "_counts"].items()]
            lines.append("")
        probe = aggregate["source_probe"]
        if probe is None:
            lines += ["probe 未采集：没有有效的请求诊断；缺失、无效或不适用状态不补零。", ""]
        else:
            lines += ["以下仅覆盖 %d 个含有效 probe 的观察；实际 0 与未采集分开。" % aggregate["probe_observations"], "",
                      "| probe 计量 | 数量 |", "| --- | --- |", "| probe 请求数 | %d |" % probe["requests"]]
            lines += ["| %s | %d |" % (key, probe[key]) for key in PROBE_COUNTS if key != "requests"]
            lines += ["", "| unknown 原因 | 请求数 |", "| --- | --- |"]
            lines += ["| %s | %d |" % (_cell(key), count) for key, count in probe["unknown_reasons"].items()]
            lines.append("")
    if diagnostics["tasks"]:
        lines += ["结束标记仅说明记录已收尾，不代表跑满时长、恢复成功或覆盖完成。", "",
                  "| task_id | task_end | 结束结果 | 结束原因 | 关联状态 | 关联原因 |", "| --- | --- | --- | --- | --- | --- |"]
        lines += ["| %s | %s | %s | %s | %s | %s |" % (_cell(task["task_id"]), "已记录" if task["task_end_recorded"] else "未记录",
                  _cell(task.get("task_end_result", "未记录")), _cell(task.get("end_reason", "未记录")),
                  _cell(task["association"]["status"]), _cell(task["association"]["reason"])) for task in diagnostics["tasks"]]
        lines.append("")
    if diagnostics["source_selections"]:
        lines += ["来源选择为独立日志，不能代替观察或作为承认观察的前提。"
                  "capabilities 仅保留日志声明；verified / tree_probe_lost 之外不据此认定已验证能力，也不据此生成 probe 计数。", "",
                  "| task_id | selection_reason | stub_alive | port_enabled | capabilities |", "| --- | --- | --- | --- | --- |"]
        for event in diagnostics["source_selections"]:
            values = (event["task_id"], event["selection_reason"], event["stub_alive"], event["port_enabled"],
                      json.dumps(event["capabilities"], ensure_ascii=False, sort_keys=True) if "capabilities" in event else "未记录")
            lines.append("| " + " | ".join(_cell(value) for value in values) + " |")
        lines.append("")
    if diagnostics["conflicts"]:
        lines += ["| 冲突 task_id | observation_id | stage | 行号（全组排除） |", "| --- | --- | --- | --- |"]
        for event in diagnostics["conflicts"]:
            lines.append("| " + " | ".join(_cell(event[key]) for key in ("task_id", "observation_id", "stage", "lines")) + " |")
        lines.append("")
    if diagnostics["issues"]:
        lines += ["| 诊断行号 | 排除或缺口原因 |", "| --- | --- |"]
        lines += ["| %s | %s |" % (_cell(item["line"]), _cell(item["reason"])) for item in diagnostics["issues"]]
        lines.append("")
    lines += ["关联脚注：匹配 task_start 目标及时间窗口仍不证明日志完整或当前 build；task_end 也不证明运行成功。", ""]
    return lines
