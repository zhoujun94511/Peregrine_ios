"""Pure string/JSON/device/app/env parsers extracted from tools/launch/core.py."""
import csv
import io
import re

from models import cache_app_names

UDID_RE = re.compile(r"^[0-9A-F]{8}-[0-9A-F]{16}\Z")
SIM_UDID_RE = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\Z")
BUNDLE_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.-]*\Z")
DEVICE_LINE_RE = re.compile(r"\(([0-9A-F]{8}-[0-9A-F]{16})\)\s*$")
VERSION_RE = re.compile(r"^(.*\S)\s+\(([0-9.]+)\)$")
GENERIC_NAMES = ("iPhone", "iPad")
TEAM_RE = re.compile(r"\bOU=([A-Z0-9]{10})\b")
ENV_RE = re.compile(r"^[A-Z][A-Z0-9_]*$")


class FieldError(RuntimeError):
    def __init__(self, field, message):
        super().__init__(message)
        self.field = field



def parse_devices(text):
    devices = []
    in_online = False
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("=="):
            in_online = line == "== Devices =="
            continue
        if not in_online:
            continue
        match = DEVICE_LINE_RE.search(line)
        if match is None:
            continue
        udid = match.group(1)
        name = line[: match.start()].strip() or udid
        devices.append({"udid": udid, "name": name, "kind": "device"})
    return devices


def sim_runtime_version(runtime):
    match = re.search(r"iOS-(\d+)-(\d+(?:-\d+)?)", runtime or "")
    if match:
        return match.group(1) + "." + match.group(2).replace("-", ".")
    match = re.search(r"iOS[ -](\d+\.\d+)", runtime or "")
    return match.group(1) if match else ""


def parse_simctl_devices(payload):
    devices = []
    for runtime, items in (payload.get("devices") or {}).items():
        if not isinstance(items, list):
            continue
        version = sim_runtime_version(runtime)
        for item in items:
            if not isinstance(item, dict) or item.get("state") != "Booted":
                continue
            if item.get("isAvailable") is False:
                continue
            udid = item.get("udid") or ""
            if SIM_UDID_RE.match(udid) is None:
                continue
            name = item.get("name") or udid
            title = "%s (%s)" % (name, version) if version else name
            devices.append(
                {
                    "udid": udid,
                    "name": title,
                    "link": "Simulator",
                    "kind": "simulator",
                    "label": "%s · Simulator" % title,
                }
            )
    return devices



def parse_connections(text):
    connections = {}
    for raw in text.splitlines():
        line = raw.strip()
        parts = line.split()
        if not parts or UDID_RE.match(parts[0]) is None:
            continue
        connections[parts[0]] = "Network" if "Network" in line else "USB"
    return connections


def unquote_field(value):
    value = value.strip()
    if len(value) >= 2 and value.startswith('"') and value.endswith('"'):
        return value[1:-1].replace('""', '"')
    return value


def parse_apps(text):
    apps = []
    reader = csv.reader(io.StringIO(text.replace(', "', ',"')))
    for row in reader:
        if len(row) < 1:
            continue
        bundle_id = unquote_field(row[0])
        if bundle_id in ("", "CFBundleIdentifier") or not BUNDLE_RE.match(bundle_id):
            continue
        if "xctrunner" in bundle_id.lower():
            continue
        version = unquote_field(row[1]) if len(row) > 1 else ""
        name = unquote_field(row[2]) if len(row) > 2 else ""
        label = "%s · %s" % (name, bundle_id) if name else bundle_id
        apps.append(
            {
                "bundleId": bundle_id,
                "name": name or bundle_id,
                "version": version,
                "label": label,
            }
        )
    apps.sort(key=lambda app: app["name"].casefold())
    cache_app_names(apps)
    return apps


def parse_team(subject):
    match = TEAM_RE.search(subject or "")
    return match.group(1) if match else ""


def whole_number(value, field, low, high, label):
    message = "%s需要是 %d 到 %d 的整数" % (label, low, high)
    if isinstance(value, str):
        value = value.strip()
        if not value.isdigit():
            raise FieldError(field, message)
        value = int(value)
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise FieldError(field, message)
    if isinstance(value, float) and not value.is_integer():
        raise FieldError(field, message)
    number = int(value)
    if number < low or number > high:
        raise FieldError(field, message)
    return number



def device_title(name, model, version):
    """Model and iOS version, led by the device name only when the user has renamed the phone."""
    title = model or name
    if version:
        title = "%s (%s)" % (title, version)
    if name and model and name not in GENERIC_NAMES and name != model:
        title = "%s · %s" % (name, title)
    return title


def marketing_names():
    from core_stub import devicectl_json
    try:
        devices = devicectl_json(["list", "devices"], 30).get("devices") or []
    except RuntimeError:
        return {}
    names = {}
    for device in devices:
        hardware = device.get("hardwareProperties") or {}
        if hardware.get("udid") and hardware.get("marketingName"):
            names[hardware["udid"]] = hardware["marketingName"]
    return names



def parse_env(pairs):
    extra = {}
    for pair in pairs or []:
        key, sep, value = pair.partition("=")
        if not sep or ENV_RE.match(key) is None:
            raise FieldError("env", "环境变量要写成 KEY=VALUE：%s" % pair)
        extra[key] = value
    return extra
