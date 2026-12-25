"""iPhone ProductType to marketing name, for go-ios, which reports only the ProductType.

Unknown identifiers are shown unchanged rather than guessed.
Cross-check and extend with:
  - https://support.apple.com/zh-cn/108044
  - https://theapplewiki.com/wiki/Models/iPhone
  - https://appledb.dev/device-selection/iPhone.html
  - https://everymac.com/ultimate-mac-lookup/?identify=iPhone18,1
"""

MARKETING_NAMES = {
    # iPhone 18 generation (2026). Apple registered iPhone19,1 to 19,7; the unconfirmed
    # ones are left out so they show as their identifier instead of a wrong name.
    # 19,3 and 19,7 are iPhone 18 Pro Max variants with different basebands.
    "iPhone19,2": "iPhone 18 Pro",
    "iPhone19,3": "iPhone 18 Pro Max",
    "iPhone19,4": "iPhone Duo",
    "iPhone19,7": "iPhone 18 Pro Max",
    # iPhone 17 series (2025-2026)
    "iPhone18,1": "iPhone 17 Pro",
    "iPhone18,2": "iPhone 17 Pro Max",
    "iPhone18,3": "iPhone 17",
    "iPhone18,4": "iPhone Air",
    "iPhone18,5": "iPhone 17e",
    # iPhone 16 series (2024)
    "iPhone17,1": "iPhone 16 Pro",
    "iPhone17,2": "iPhone 16 Pro Max",
    "iPhone17,3": "iPhone 16",
    "iPhone17,4": "iPhone 16 Plus",
    "iPhone17,5": "iPhone 16e",
    # iPhone 15 series (2023)
    "iPhone15,4": "iPhone 15",
    "iPhone15,5": "iPhone 15 Plus",
    "iPhone16,1": "iPhone 15 Pro",
    "iPhone16,2": "iPhone 15 Pro Max",
    # iPhone 14 series (2022)
    "iPhone14,7": "iPhone 14",
    "iPhone14,8": "iPhone 14 Plus",
    "iPhone15,2": "iPhone 14 Pro",
    "iPhone15,3": "iPhone 14 Pro Max",
    # iPhone SE (3rd generation, 2022)
    "iPhone14,6": "iPhone SE (3rd generation)",
    # iPhone 13 series (2021)
    "iPhone14,2": "iPhone 13 Pro",
    "iPhone14,3": "iPhone 13 Pro Max",
    "iPhone14,4": "iPhone 13 mini",
    "iPhone14,5": "iPhone 13",
    # iPhone 12 series (2020)
    "iPhone13,1": "iPhone 12 mini",
    "iPhone13,2": "iPhone 12",
    "iPhone13,3": "iPhone 12 Pro",
    "iPhone13,4": "iPhone 12 Pro Max",
    # iPhone SE (2nd generation, 2020)
    "iPhone12,8": "iPhone SE (2nd generation)",
    # iPhone 11 series (2019)
    "iPhone12,1": "iPhone 11",
    "iPhone12,3": "iPhone 11 Pro",
    "iPhone12,5": "iPhone 11 Pro Max",
    # iPhone XS / XS Max / XR (2018)
    "iPhone11,2": "iPhone XS",
    "iPhone11,4": "iPhone XS Max",
    "iPhone11,6": "iPhone XS Max",
    "iPhone11,8": "iPhone XR",
    # iPhone X / 8 / 8 Plus (2017)
    "iPhone10,1": "iPhone 8",
    "iPhone10,2": "iPhone 8 Plus",
    "iPhone10,3": "iPhone X",
    "iPhone10,4": "iPhone 8",
    "iPhone10,5": "iPhone 8 Plus",
    "iPhone10,6": "iPhone X",
    # iPhone 7 / 7 Plus (2016)
    "iPhone9,1": "iPhone 7",
    "iPhone9,2": "iPhone 7 Plus",
    "iPhone9,3": "iPhone 7",
    "iPhone9,4": "iPhone 7 Plus",
    # iPhone SE (1st generation, 2016)
    "iPhone8,4": "iPhone SE (1st generation)",
    # iPhone 6s / 6s Plus (2015)
    "iPhone8,1": "iPhone 6s",
    "iPhone8,2": "iPhone 6s Plus",
    # iPhone 6 / 6 Plus (2014)
    "iPhone7,1": "iPhone 6 Plus",
    "iPhone7,2": "iPhone 6",
    # iPhone 5s / 5c (2013), iPhone 5 (2012)
    "iPhone5,1": "iPhone 5",
    "iPhone5,2": "iPhone 5",
    "iPhone5,3": "iPhone 5c",
    "iPhone5,4": "iPhone 5c",
    "iPhone6,1": "iPhone 5s",
    "iPhone6,2": "iPhone 5s",
    # iPhone 4S (2011), iPhone 4 (2010)
    "iPhone3,1": "iPhone 4",
    "iPhone3,2": "iPhone 4",
    "iPhone3,3": "iPhone 4",
    "iPhone4,1": "iPhone 4S",
    # iPhone 3GS / 3G / original
    "iPhone1,1": "iPhone",
    "iPhone1,2": "iPhone 3G",
    "iPhone2,1": "iPhone 3GS",
}


def marketing_name(product_type):
    key = (product_type or "").strip()
    return MARKETING_NAMES.get(key, key)


_APP_NAME_CACHE_PATH = __import__("pathlib").Path(__file__).resolve().parent / ".run" / "app-names.json"


def cache_app_names(apps, cache_path=None):
    """Persist real device CFBundleDisplayName mappings so reports always show real app names."""
    import json
    from fsutil import atomic_write_text, file_lock
    path = __import__("pathlib").Path(cache_path) if cache_path else _APP_NAME_CACHE_PATH
    merged = {}
    with file_lock(path):
        if path.is_file():
            try:
                loaded = json.loads(path.read_text(encoding="utf-8"))
                if isinstance(loaded, dict):
                    merged.update({str(k): str(v) for k, v in loaded.items() if k and v})
            except (OSError, ValueError):
                pass
        changed = False
        for app in apps or []:
            if not isinstance(app, dict):
                continue
            bid = str(app.get("bundleId") or app.get("bundle_id") or "").strip()
            name = str(app.get("name") or "").strip()
            if bid and name and name != bid and merged.get(bid) != name:
                merged[bid] = name
                changed = True
        if changed:
            try:
                atomic_write_text(path, json.dumps(dict(sorted(merged.items())), ensure_ascii=False, indent=2) + "\n")
            except OSError:
                pass
    return merged


def resolve_app_name(bundle_id, explicit="", cache_path=None):
    """Resolve app display name dynamically from run-status.json or real-device CFBundleDisplayName cache."""
    import json
    bid = str(bundle_id or "").strip()
    exp = str(explicit or "").strip()
    if exp and exp != bid:
        return exp
    if not bid:
        return ""
    path = __import__("pathlib").Path(cache_path) if cache_path else _APP_NAME_CACHE_PATH
    if path.is_file():
        try:
            loaded = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                cached = str(loaded.get(bid) or "").strip()
                if cached and cached != bid:
                    return cached
        except (OSError, ValueError):
            pass
    return ""


def format_app_label(bundle_id, app_name="", *, markdown_code=False):
    """Format '应用名 (bundle_id)' or '应用名 (`bundle_id`)' when real display name is available."""
    bid = str(bundle_id or "").strip()
    name = resolve_app_name(bid, explicit=app_name)
    bid_str = f"`{bid}`" if (markdown_code and bid) else bid
    if name and bid and name != bid:
        return f"{name} ({bid_str})"
    return bid_str or name
