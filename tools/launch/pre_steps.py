#!/usr/bin/env python3
"""Optional declarative pre-steps compiler for Peregrine Runner (PGCaseSchedule).

Compiles a lightweight list of human-readable business steps (e.g. skip login,
pick a test photo, enter the AI recognition result flow) into the native
``PEREGRINE_REPLAY_CASES_JSON`` format already executed by ``PGTestRun.m`` /
``PGCaseSchedule.m`` before autonomous exploration starts.

Example JSON (either inline ``"pre_steps"`` in a suite entry or a ``.json`` file)::

    [
      {"act": "click", "text": "Continue"},
      {"act": "wait", "duration": 2},
      {"act": "click", "id": "camera_album_btn"},
      {"act": "type", "id": "search_input", "text": "monstera"},
      {"act": "deeplink", "url": "demoplant://identify"}
    ]
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any

ACTION_ALIASES = {
    "tap": "CLICK",
    "click": "CLICK",
    "press": "CLICK",
    "long_press": "LONG_PRESS",
    "longpress": "LONG_PRESS",
    "type": "TYPE",
    "input": "TYPE",
    "wait": "WAIT",
    "sleep": "WAIT",
    "back": "BACK",
    "home": "HOME",
    "swipe_up": "SWIPE_UP",
    "swipe_down": "SWIPE_DOWN",
    "swipe_left": "SWIPE_LEFT",
    "swipe_right": "SWIPE_RIGHT",
    "deeplink": "SCHEMA",
    "schema": "SCHEMA",
    "open_url": "SCHEMA",
}


def normalize_pre_step(raw: dict[str, Any], index: int = 0) -> dict[str, Any]:
    """Validate and convert one declarative pre-step into a PGOperate dictionary."""
    if not isinstance(raw, dict):
        raise ValueError(f"pre_steps[{index}] must be an object")
    act_raw = str(raw.get("act") or raw.get("action") or "").strip()
    if not act_raw:
        raise ValueError(f"pre_steps[{index}] missing 'act'")
    act = ACTION_ALIASES.get(act_raw.lower(), act_raw.upper())

    step: dict[str, Any] = {"act": act}
    name = str(raw.get("name") or f"pre_step_{index + 1}").strip()
    if name:
        step["name"] = name

    if act == "SCHEMA":
        url = str(raw.get("url") or raw.get("schema") or raw.get("text") or "").strip()
        if not url:
            raise ValueError(f"pre_steps[{index}] SCHEMA/deeplink requires 'url'")
        step["name"] = url
        return step

    if raw.get("text") is not None:
        step["text"] = str(raw["text"])
    if raw.get("id") is not None:
        step["id"] = str(raw["id"])
    elif raw.get("identifier") is not None:
        step["id"] = str(raw["identifier"])

    if raw.get("duration") is not None:
        step["duration"] = max(1, int(float(raw["duration"])))
    elif act == "WAIT":
        step["duration"] = 2

    if raw.get("throttle") is not None:
        step["throttle"] = max(0.0, float(raw["throttle"]))

    pos = raw.get("pos")
    if isinstance(pos, (list, tuple)) and len(pos) >= 4:
        step["pos"] = [int(round(float(v))) for v in pos[:4]]
    elif raw.get("x") is not None and raw.get("y") is not None:
        x = int(round(float(raw["x"])))
        y = int(round(float(raw["y"])))
        w = int(round(float(raw.get("w", raw.get("width", 44)))))
        h = int(round(float(raw.get("h", raw.get("height", 44)))))
        step["pos"] = [x, y, max(1, w), max(1, h)]

    return step


def load_pre_steps_spec(spec: str | Path | list[dict[str, Any]] | dict[str, Any]) -> tuple[list[dict[str, Any]], str, str]:
    """Load pre-steps from a file path, inline list, or dict ``{name, schema, steps}``.

    Returns ``(steps, case_name, schema_url)``.
    """
    case_name = "pre_steps"
    schema_url = ""
    raw_obj: Any = spec
    if isinstance(spec, (str, Path)):
        p = Path(spec).expanduser()
        if not p.is_file():
            raise FileNotFoundError(f"pre_steps file not found: {spec}")
        raw_obj = json.loads(p.read_text(encoding="utf-8"))
        case_name = p.stem or case_name

    if isinstance(raw_obj, dict):
        case_name = str(raw_obj.get("name") or case_name).strip() or case_name
        schema_url = str(raw_obj.get("schema") or raw_obj.get("deeplink") or "").strip()
        raw_steps = raw_obj.get("steps") or raw_obj.get("pre_steps") or []
    elif isinstance(raw_obj, list):
        raw_steps = raw_obj
    else:
        raise ValueError("pre_steps must be a JSON list, object with 'steps', or file path")

    steps = [normalize_pre_step(item, idx) for idx, item in enumerate(raw_steps)]
    return steps, case_name, schema_url


def compile_pre_steps_to_runner_cases(
    spec: str | Path | list[dict[str, Any]] | dict[str, Any],
) -> list[dict[str, Any]]:
    """Compile pre-steps into a PGCaseSchedule-compatible cases array (timeout=0, restart=false)."""
    steps, case_name, schema_url = load_pre_steps_spec(spec)
    if not steps and not schema_url:
        return []
    case_obj: dict[str, Any] = {
        "name": case_name,
        "timeout": 0,
        "restart": False,
        "steps": steps,
    }
    if schema_url:
        case_obj["schema"] = schema_url
    return [case_obj]


def encode_runner_cases_env(
    spec: str | Path | list[dict[str, Any]] | dict[str, Any],
    existing_json: str = "",
) -> str:
    """Serialize compiled pre-steps as compact JSON, prepending ahead of any existing cases."""
    cases = compile_pre_steps_to_runner_cases(spec)
    if existing_json:
        try:
            prev = json.loads(existing_json)
            if isinstance(prev, list):
                cases.extend(prev)
        except (TypeError, ValueError, json.JSONDecodeError):
            pass
    return json.dumps(cases, ensure_ascii=False, separators=(",", ":"))
