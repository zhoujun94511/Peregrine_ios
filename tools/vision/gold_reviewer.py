#!/usr/bin/env python3
"""Lightweight local web reviewer for Peregrine Gold vision labels.

Starts a local HTTP server (default 127.0.0.1:8787) to inspect YOLO bounding boxes
on ``data/vision_dataset/images/{train,val}`` and promote audited labels into
``data/vision_dataset/labels_gold/{train,val}`` with keyboard shortcuts:

  A         Approve current boxes directly into labels_gold/
  S         Save edited boxes into labels_gold/
  D / Del   Delete selected box
  N / ->    Next image
  P / <-    Previous image
  Drag      Draw a new box with the active class

Pure Python stdlib — no Flask or third-party web framework required.
"""
from __future__ import annotations

import argparse
import json
import mimetypes
import os
import re
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_DATASET_DIR = REPO_ROOT / "tools" / "vision" / ".local" / "dataset_v2"
IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp"}
STEM_RE = re.compile(r"^[A-Za-z0-9._-]+$")

try:
    from taxonomy import V2_CLASSES as _TAXONOMY_V2_CLASSES
    DEFAULT_CLASSES = list(_TAXONOMY_V2_CLASSES)
except ImportError:
    DEFAULT_CLASSES = [
        "close_icon",
        "skip_icon",
        "ad_badge",
        "back_icon",
        "more_menu",
        "play_pause",
        "icon_button",
        "button_text",
        "list_card",
        "tab_item",
        "popup_modal",
        "text_input",
        "toggle_switch",
        "purchase_cta",
        "destructive_icon",
    ]


def load_class_names(dataset_dir: Path) -> list[str]:
    classes_file = Path(dataset_dir) / "classes.txt"
    if classes_file.is_file():
        lines = [line.strip() for line in classes_file.read_text(encoding="utf-8").splitlines() if line.strip()]
        if lines:
            return lines
    return list(DEFAULT_CLASSES)


def parse_yolo_file(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    boxes: list[dict[str, Any]] = []
    for raw in path.read_text(encoding="utf-8", errors="ignore").splitlines():
        parts = raw.strip().split()
        if len(parts) < 5:
            continue
        try:
            cls_id = int(float(parts[0]))
            cx, cy, w, h = (float(parts[1]), float(parts[2]), float(parts[3]), float(parts[4]))
        except ValueError:
            continue
        if w <= 0.0 or h <= 0.0:
            continue
        boxes.append({
            "cls": cls_id,
            "cx": round(min(max(cx, 0.0), 1.0), 6),
            "cy": round(min(max(cy, 0.0), 1.0), 6),
            "w": round(min(max(w, 0.001), 1.0), 6),
            "h": round(min(max(h, 0.001), 1.0), 6),
        })
    return boxes


def format_yolo_boxes(boxes: list[dict[str, Any]], num_classes: int) -> str:
    lines: list[str] = []
    for box in boxes:
        cls_id = int(box["cls"])
        if cls_id < 0 or cls_id >= num_classes:
            raise ValueError(f"class id out of range: {cls_id}")
        cx = min(max(float(box["cx"]), 0.0), 1.0)
        cy = min(max(float(box["cy"]), 0.0), 1.0)
        w = min(max(float(box["w"]), 0.001), 1.0)
        h = min(max(float(box["h"]), 0.001), 1.0)
        lines.append(f"{cls_id} {cx:.6f} {cy:.6f} {w:.6f} {h:.6f}")
    return ("\n".join(lines) + "\n") if lines else ""


def list_dataset_items(
    dataset_dir: Path,
    split: str = "val",
    mode: str = "unreviewed",
    class_filter: int | None = None,
    priority: str = "rare",
) -> list[dict[str, Any]]:
    if split not in ("train", "val"):
        raise ValueError(f"invalid split: {split}")
    root = Path(dataset_dir)
    img_dir = root / "images" / split
    lbl_dir = root / "labels" / split
    gold_dir = root / "labels_gold" / split
    if not img_dir.is_dir():
        return []

    classes = load_class_names(root)
    rare_class_names = {
        "close_icon", "skip_icon", "ad_badge", "back_icon", "more_menu", "play_pause",
        "destructive_icon", "toggle_switch", "purchase_cta", "popup_modal",
    }
    rare_ids = {idx for idx, name in enumerate(classes) if name in rare_class_names}

    items: list[dict[str, Any]] = []
    for img_path in sorted(img_dir.iterdir()):
        if not img_path.is_file() or img_path.suffix.lower() not in IMAGE_EXTS:
            continue
        stem = img_path.stem
        gold_path = gold_dir / f"{stem}.txt"
        lbl_path = lbl_dir / f"{stem}.txt"
        is_gold = gold_path.is_file()
        if mode == "unreviewed" and is_gold:
            continue
        if mode == "gold" and not is_gold:
            continue
        active_path = gold_path if is_gold else lbl_path
        boxes = parse_yolo_file(active_path)
        if class_filter is not None and not any(b["cls"] == class_filter for b in boxes):
            continue
        rare_hits = sum(1 for b in boxes if b["cls"] in rare_ids)
        items.append({
            "stem": stem,
            "filename": img_path.name,
            "split": split,
            "is_gold": is_gold,
            "box_count": len(boxes),
            "rare_hits": rare_hits,
        })
    if priority == "rare":
        items.sort(key=lambda x: (-int(x["rare_hits"]), x["stem"]))
    return items


_SAVE_LOCK = threading.Lock()
MAX_POST_BYTES = 2_000_000


def _atomic_write_text(path: Path, text: str) -> None:
    """Write via temp file + os.replace so a crash never leaves a truncated (empty == "gold, no boxes") label."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=path.name + ".", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def save_gold_labels(
    dataset_dir: Path,
    split: str,
    stem: str,
    boxes: list[dict[str, Any]],
    num_classes: int,
    sync_labels: bool = False,
) -> Path:
    if split not in ("train", "val"):
        raise ValueError(f"invalid split: {split}")
    if not stem or not STEM_RE.match(stem) or stem.startswith("."):
        raise ValueError(f"invalid stem: {stem}")
    content = format_yolo_boxes(boxes, num_classes)
    gold_dir = Path(dataset_dir) / "labels_gold" / split
    gold_path = gold_dir / f"{stem}.txt"
    with _SAVE_LOCK:
        _atomic_write_text(gold_path, content)
        if sync_labels:
            _atomic_write_text(Path(dataset_dir) / "labels" / split / f"{stem}.txt", content)
    return gold_path


INDEX_HTML = """<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>Peregrine Gold Label Reviewer</title>
<style>
  :root { color-scheme: dark; --bg: #0b1220; --panel: #121b2d; --line: #23314d; --fg: #e6eefc; --muted: #8fa2c4; --ok: #38d399; --bad: #f87171; }
  * { box-sizing: border-box; }
  body { margin: 0; font: 13px/1.4 -apple-system, BlinkMacSystemFont, sans-serif; background: var(--bg); color: var(--fg); display: flex; flex-direction: column; height: 100vh; }
  header { display: flex; align-items: center; gap: 10px; padding: 8px 14px; background: var(--panel); border-bottom: 1px solid var(--line); flex-wrap: wrap; }
  header select, header button { height: 28px; background: #19243b; color: var(--fg); border: 1px solid var(--line); border-radius: 4px; padding: 0 8px; cursor: pointer; }
  header button.primary { background: #143d2b; border-color: #2f8f63; color: #6ef0b8; font-weight: 600; }
  header button.danger { background: #3b1820; border-color: #823140; color: #ff9ba8; }
  main { flex: 1; display: grid; grid-template-columns: 1fr 280px; min-height: 0; }
  .stage { position: relative; display: flex; align-items: center; justify-content: center; overflow: auto; padding: 12px; }
  canvas { max-width: 100%; max-height: calc(100vh - 96px); border: 1px solid var(--line); cursor: crosshair; }
  aside { border-left: 1px solid var(--line); background: var(--panel); display: flex; flex-direction: column; padding: 10px; gap: 8px; overflow: auto; }
  .meta { color: var(--muted); font-size: 12px; }
  .box-list { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; gap: 4px; }
  .box-list li { display: flex; justify-content: space-between; align-items: center; padding: 5px 8px; border-radius: 4px; background: #182338; cursor: pointer; font-size: 12px; }
  .box-list li.selected { outline: 1px solid var(--ok); background: #1d2d47; }
  .shortcuts { margin-top: auto; padding-top: 8px; border-top: 1px solid var(--line); color: var(--muted); font-size: 11px; line-height: 1.6; }
</style>
</head>
<body>
<header>
  <strong>Gold Reviewer</strong>
  <select id="split"><option value="val">val</option><option value="train">train</option></select>
  <select id="mode"><option value="unreviewed">未审阅</option><option value="all">全部</option><option value="gold">仅 Gold</option></select>
  <select id="class-filter"><option value="">全部类别</option></select>
  <button id="prev">上一张 (P)</button>
  <button id="next">下一张 (N)</button>
  <select id="active-class"></select>
  <button id="approve" class="primary">通过并下一张 (A)</button>
  <button id="save">保存 Gold (S)</button>
  <button id="del" class="danger">删选中框 (D)</button>
  <span id="progress" class="meta">0 / 0</span>
</header>
<main>
  <div class="stage"><canvas id="canvas"></canvas></div>
  <aside>
    <div id="info" class="meta">加载中...</div>
    <ul id="box-list" class="box-list"></ul>
    <div class="shortcuts">
      快捷键: <b>A</b> 直接通过进 Gold · <b>S</b> 保存 · <b>D</b> 删选中框 · <b>N/→</b> 下一张 · <b>P/←</b> 上一张 · 鼠标拖拽画新框 · 单击框选中后改顶部下拉框可改类。
    </div>
  </aside>
</main>
<script>
const PALETTE = ["#ff5c5c","#ff9f43","#feca57","#48dbfb","#1dd1a1","#5f27cd","#ff6b81","#54a0ff","#00d2d3","#c8d6e5","#e84393","#00b894","#fdcb6e","#e17055","#d63031","#74b9ff"];
let classes = [], items = [], idx = 0, boxes = [], selected = -1, img = new Image();
let dragging = false, dragStart = null, dragCur = null;

const splitEl = document.getElementById("split");
const modeEl = document.getElementById("mode");
const filterEl = document.getElementById("class-filter");
const activeClsEl = document.getElementById("active-class");
const progressEl = document.getElementById("progress");
const infoEl = document.getElementById("info");
const listEl = document.getElementById("box-list");
const canvas = document.getElementById("canvas");
const ctx = canvas.getContext("2d");

async function api(url, opts) {
  const r = await fetch(url, opts);
  const d = await r.json();
  if (!r.ok) throw new Error(d.error || r.statusText);
  return d;
}

async function init() {
  const meta = await api("/api/meta");
  classes = meta.classes || [];
  classes.forEach((name, i) => {
    filterEl.add(new Option(`${i}: ${name}`, String(i)));
    activeClsEl.add(new Option(`${i}: ${name}`, String(i)));
  });
  await loadItems();
}

async function loadItems() {
  const qs = new URLSearchParams({ split: splitEl.value, mode: modeEl.value });
  if (filterEl.value !== "") qs.set("cls", filterEl.value);
  const d = await api("/api/items?" + qs.toString());
  items = d.items || [];
  idx = 0;
  await loadCurrent();
}

async function loadCurrent() {
  selected = -1;
  if (!items.length) {
    progressEl.textContent = "0 / 0";
    infoEl.textContent = "当前筛选下没有图片";
    boxes = [];
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    renderList();
    return;
  }
  idx = Math.max(0, Math.min(idx, items.length - 1));
  const cur = items[idx];
  progressEl.textContent = `${idx + 1} / ${items.length} ${cur.is_gold ? "[GOLD]" : "[AUTO]"}`;
  infoEl.textContent = `${cur.split}/${cur.filename}`;
  const d = await api(`/api/item?split=${encodeURIComponent(cur.split)}&stem=${encodeURIComponent(cur.stem)}`);
  boxes = d.boxes || [];
  img = new Image();
  img.onload = () => {
    canvas.width = img.naturalWidth;
    canvas.height = img.naturalHeight;
    draw();
  };
  img.src = `/api/image?split=${encodeURIComponent(cur.split)}&filename=${encodeURIComponent(cur.filename)}`;
  renderList();
}

function draw() {
  if (!img.naturalWidth) return;
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  ctx.drawImage(img, 0, 0);
  boxes.forEach((b, i) => {
    const x = (b.cx - b.w / 2) * canvas.width;
    const y = (b.cy - b.h / 2) * canvas.height;
    const w = b.w * canvas.width;
    const h = b.h * canvas.height;
    const color = PALETTE[b.cls % PALETTE.length];
    ctx.lineWidth = i === selected ? 4 : 2;
    ctx.strokeStyle = color;
    ctx.strokeRect(x, y, w, h);
    const label = classes[b.cls] || String(b.cls);
    ctx.font = "bold 14px sans-serif";
    const tw = ctx.measureText(label).width + 8;
    ctx.fillStyle = color;
    ctx.fillRect(x, Math.max(0, y - 18), tw, 18);
    ctx.fillStyle = "#000";
    ctx.fillText(label, x + 4, Math.max(13, y - 4));
  });
  if (dragging && dragStart && dragCur) {
    ctx.lineWidth = 2;
    ctx.setLineDash([6, 4]);
    ctx.strokeStyle = "#fff";
    ctx.strokeRect(dragStart.x, dragStart.y, dragCur.x - dragStart.x, dragCur.y - dragStart.y);
    ctx.setLineDash([]);
  }
}

function renderList() {
  listEl.innerHTML = "";
  boxes.forEach((b, i) => {
    const li = document.createElement("li");
    if (i === selected) li.className = "selected";
    li.textContent = `#${i} ${classes[b.cls] || b.cls} (${b.w.toFixed(2)}x${b.h.toFixed(2)})`;
    li.onclick = () => { selected = i; activeClsEl.value = String(b.cls); draw(); renderList(); };
    listEl.appendChild(li);
  });
}

function canvasPoint(e) {
  const r = canvas.getBoundingClientRect();
  return { x: (e.clientX - r.left) * (canvas.width / r.width), y: (e.clientY - r.top) * (canvas.height / r.height) };
}

canvas.onmousedown = (e) => {
  if (!items.length) return;
  const pt = canvasPoint(e);
  for (let i = boxes.length - 1; i >= 0; i--) {
    const b = boxes[i];
    const x1 = (b.cx - b.w / 2) * canvas.width, y1 = (b.cy - b.h / 2) * canvas.height;
    const x2 = x1 + b.w * canvas.width, y2 = y1 + b.h * canvas.height;
    if (pt.x >= x1 && pt.x <= x2 && pt.y >= y1 && pt.y <= y2) {
      selected = i;
      activeClsEl.value = String(b.cls);
      draw();
      renderList();
      return;
    }
  }
  dragging = true;
  dragStart = pt;
  dragCur = pt;
};
canvas.onmousemove = (e) => { if (dragging) { dragCur = canvasPoint(e); draw(); } };
canvas.onmouseup = () => {
  if (!dragging) return;
  dragging = false;
  const x1 = Math.min(dragStart.x, dragCur.x), y1 = Math.min(dragStart.y, dragCur.y);
  const w = Math.abs(dragCur.x - dragStart.x), h = Math.abs(dragCur.y - dragStart.y);
  if (w > 6 && h > 6 && canvas.width && canvas.height) {
    boxes.push({ cls: Number(activeClsEl.value || 0), cx: (x1 + w / 2) / canvas.width, cy: (y1 + h / 2) / canvas.height, w: w / canvas.width, h: h / canvas.height });
    selected = boxes.length - 1;
  }
  draw();
  renderList();
};

activeClsEl.onchange = () => {
  if (selected >= 0 && selected < boxes.length) {
    boxes[selected].cls = Number(activeClsEl.value);
    draw();
    renderList();
  }
};

async function saveCurrent(advance) {
  if (!items.length) return;
  const cur = items[idx];
  await api("/api/save", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ split: cur.split, stem: cur.stem, boxes })
  });
  cur.is_gold = true;
  if (advance) {
    if (modeEl.value === "unreviewed") { items.splice(idx, 1); } else { idx = Math.min(items.length - 1, idx + 1); }
    await loadCurrent();
  } else {
    progressEl.textContent = `${idx + 1} / ${items.length} [GOLD]`;
  }
}

document.getElementById("prev").onclick = () => { idx = Math.max(0, idx - 1); loadCurrent(); };
document.getElementById("next").onclick = () => { idx = Math.min(items.length - 1, idx + 1); loadCurrent(); };
document.getElementById("approve").onclick = () => saveCurrent(true);
document.getElementById("save").onclick = () => saveCurrent(false);
document.getElementById("del").onclick = () => { if (selected >= 0) { boxes.splice(selected, 1); selected = -1; draw(); renderList(); } };
splitEl.onchange = loadItems;
modeEl.onchange = loadItems;
filterEl.onchange = loadItems;

window.addEventListener("keydown", (e) => {
  if (e.target.tagName === "SELECT" || e.target.tagName === "INPUT") return;
  if (e.key === "a" || e.key === "A") saveCurrent(true);
  else if (e.key === "s" || e.key === "S") saveCurrent(false);
  else if (e.key === "d" || e.key === "D" || e.key === "Backspace" || e.key === "Delete") {
    if (selected >= 0) { boxes.splice(selected, 1); selected = -1; draw(); renderList(); }
  }
  else if (e.key === "n" || e.key === "N" || e.key === "ArrowRight") { idx = Math.min(items.length - 1, idx + 1); loadCurrent(); }
  else if (e.key === "p" || e.key === "P" || e.key === "ArrowLeft") { idx = Math.max(0, idx - 1); loadCurrent(); }
});

init();
</script>
</body>
</html>
"""


def make_handler(dataset_dir: Path, sync_labels: bool = False):
    classes = load_class_names(dataset_dir)

    class GoldHandler(BaseHTTPRequestHandler):
        def _send_json(self, code: int, payload: Any):
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            parsed = urlparse(self.path)
            qs = parse_qs(parsed.query)
            if parsed.path == "/":
                body = INDEX_HTML.encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            if parsed.path == "/api/meta":
                self._send_json(200, {"classes": classes, "dataset": str(dataset_dir)})
                return
            if parsed.path == "/api/items":
                split = (qs.get("split") or ["val"])[0]
                mode = (qs.get("mode") or ["unreviewed"])[0]
                priority = (qs.get("priority") or ["rare"])[0]
                cls_raw = (qs.get("cls") or [""])[0]
                cls_filter = int(cls_raw) if cls_raw.isdigit() else None
                try:
                    items = list_dataset_items(dataset_dir, split=split, mode=mode, class_filter=cls_filter, priority=priority)
                except ValueError as exc:
                    self._send_json(400, {"error": str(exc)})
                    return
                self._send_json(200, {"items": items})
                return
            if parsed.path == "/api/item":
                split = (qs.get("split") or ["val"])[0]
                stem = (qs.get("stem") or [""])[0]
                if split not in ("train", "val") or not STEM_RE.match(stem):
                    self._send_json(400, {"error": "invalid split or stem"})
                    return
                gold_path = dataset_dir / "labels_gold" / split / f"{stem}.txt"
                lbl_path = dataset_dir / "labels" / split / f"{stem}.txt"
                active = gold_path if gold_path.is_file() else lbl_path
                self._send_json(200, {"boxes": parse_yolo_file(active), "is_gold": gold_path.is_file()})
                return
            if parsed.path == "/api/image":
                split = (qs.get("split") or ["val"])[0]
                filename = (qs.get("filename") or [""])[0]
                if split not in ("train", "val") or "/" in filename or "\\" in filename or ".." in filename:
                    self._send_json(400, {"error": "invalid filename"})
                    return
                path = dataset_dir / "images" / split / filename
                if not path.is_file():
                    self._send_json(404, {"error": "image not found"})
                    return
                ctype = mimetypes.guess_type(str(path))[0] or "application/octet-stream"
                data = path.read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            self._send_json(404, {"error": "not found"})

        def do_POST(self):
            parsed = urlparse(self.path)
            if parsed.path != "/api/save":
                self._send_json(404, {"error": "not found"})
                return
            try:
                length = int(self.headers.get("Content-Length") or "0")
            except (TypeError, ValueError):
                self._send_json(400, {"error": "invalid Content-Length"})
                return
            if length < 0:
                self._send_json(400, {"error": "negative Content-Length"})
                return
            if length > MAX_POST_BYTES:
                self._send_json(413, {"error": "payload too large"})
                return
            raw = self.rfile.read(length)
            try:
                payload = json.loads(raw.decode("utf-8"))
                if not isinstance(payload, dict):
                    raise ValueError("payload must be a JSON object")
                out_path = save_gold_labels(
                    dataset_dir,
                    payload.get("split") or "",
                    payload.get("stem") or "",
                    payload.get("boxes") or [],
                    num_classes=len(classes),
                    sync_labels=sync_labels,
                )
            except (ValueError, KeyError, TypeError, UnicodeDecodeError) as exc:
                self._send_json(400, {"error": str(exc)})
                return
            self._send_json(200, {"saved": str(out_path)})

        def log_message(self, fmt, *args):
            return

    return GoldHandler


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Local web reviewer for Peregrine Gold labels.")
    parser.add_argument("--dataset", default=str(DEFAULT_DATASET_DIR))
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--sync-labels", action="store_true", help="Also mirror saved gold labels into labels/<split>/")
    args = parser.parse_args(argv)

    dataset_dir = Path(args.dataset).resolve()
    server = ThreadingHTTPServer((args.host, args.port), make_handler(dataset_dir, sync_labels=args.sync_labels))
    print(f"Peregrine Gold Reviewer: http://{args.host}:{args.port}/ (dataset={dataset_dir})", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
