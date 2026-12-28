"""HTTP request handler and bounded server extracted from tools/launch/server.py."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hmac
import html
import json
import os
import pathlib
import re
import socket
import subprocess
import tempfile
import threading
import time
import webbrowser
from urllib.parse import parse_qs, urlparse

from core import (
    FieldError,
    RUN_DIR,
    backend,
    is_target,
    tool_path,
    write_export,
)
from repro_report import generate_repro_report
from trend_report import build_trends, render_trends_html
from server_suite import (
    REPRO_LOCK,
    rounds_root,
    list_recent_runs,
    list_suite_templates,
    load_defect_ledger,
    load_run_report,
)


_SERVER_MOD = None


class _NsProxy:
    def __init__(self, ns):
        self._ns = ns

    def __getattr__(self, name):
        try:
            return self._ns[name]
        except KeyError as exc:
            raise AttributeError(name) from exc


def bind_server(ns, mod_name="server"):
    global _SERVER_MOD
    if mod_name == "server" or _SERVER_MOD is None:
        _SERVER_MOD = _NsProxy(ns)


def _server():
    if _SERVER_MOD is not None:
        return _SERVER_MOD
    import server
    return server


class Handler(BaseHTTPRequestHandler):
    timeout = 15

    def _host_allowed(self):
        raw_host = (self.headers.get("Host") or "").strip()
        if not raw_host:
            return True
        try:
            hostname = (urlparse("http://" + raw_host).hostname or "").strip().lower()
        except ValueError:
            return False
        if hostname in ("127.0.0.1", "localhost", "::1"):
            return True
        allowed = {
            (os.environ.get("PEREGRINE_LAUNCH_HOST") or "").strip().lower(),
            (_server().lan_address() or "").strip().lower(),
        }
        for item in (os.environ.get("PEREGRINE_ALLOWED_HOSTS") or "").split(","):
            entry = item.strip()
            if not entry:
                continue
            try:
                norm = (urlparse("http://" + entry).hostname or entry).strip().lower()
            except ValueError:
                norm = entry.lower()
            allowed.add(norm)
        if hostname.endswith(".local") and hostname in {socket.gethostname().strip().lower(), socket.gethostname().strip().lower() + ".local"}:
            return True
        return bool(hostname) and hostname in allowed

    def _idle_status(self, udid=""):
        clean = udid if is_target(udid) else ""
        return {
            "udid": clean,
            "bundleId": "",
            "duration": 1,
            "throttle": 300,
            "dataport": 0,
            "test": "explore",
            "shots": "off",
            "perf": False,
            "backend": _server().backend(),
            "running": False,
            "preparing": False,
            "collecting": False,
            "outcome": "unknown",
            "exitCode": None,
            "testExitCode": None,
            "evidence": "unknown",
            "evidenceErrors": [],
            "diagnostics": {},
            "stubCheck": "",
            "simulator": _server().is_simulator(clean) if clean else False,
            "hasExport": False,
            "hasLog": False,
            "log": "",
            "task_end_result": None,
            "end_reason": None,
        }

    def do_GET(self):
        if not self._host_allowed():
            self._send_json(403, {"error": "拒绝非法 Host 请求"})
            return
        route = urlparse(self.path).path
        if route in _server().STATIC_PAGES:
            self._send_file(*_server().STATIC_PAGES[route])
            return
        if route.startswith("/api/") and not self._authorized():
            self._send_json(401, {"error": "缺少或无效的访问令牌"})
            return
        if route.startswith("/api/") and not self._origin_allowed():
            self._send_json(403, {"error": "拒绝跨站 API 请求"})
            return
        if route == "/api/devices":
            self._send_devices()
            return
        if route == "/api/apps":
            self._send_apps()
            return
        if route == "/api/status":
            query = parse_qs(urlparse(self.path).query)
            req_udid = (query.get("udid") or [""])[0].strip()
            session = self._session_from_query()
            if session is None:
                self._send_json(200, self._idle_status(req_udid))
            else:
                self._send_json(200, session.status())
            return
        if route == "/api/sessions":
            self._send_json(200, {"sessions": _server().SESSIONS.summaries()})
            return
        if route == "/api/runs":
            self._send_runs()
            return
        if route == "/api/suites":
            self._send_json(200, {"suites": list_suite_templates()})
            return
        if route == "/api/suite/status":
            self._send_json(200, _server().SUITE_JOB.status())
            return
        if route == "/api/defects":
            self._send_json(200, load_defect_ledger())
            return
        if route == "/api/visual-diff":
            self._send_visual_diff()
            return
        if route.startswith("/api/suite-reports/"):
            name = route[len("/api/suite-reports/"):].strip("/")
            m_repro = re.match(r"^(run-[0-9]{8}-[0-9]{6}(?:-[A-Za-z0-9._-]+)?)/repro-report\.html$", name)
            if m_repro:
                self._send_run_repro(m_repro.group(1))
                return
            self._send_suite_report_html(name)
            return
        if route == "/api/trends":
            self._send_json(200, build_trends(_server()._rounds_root()))
            return
        if route == "/api/trends/html":
            body = render_trends_html(build_trends(_server()._rounds_root())).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            self.wfile.write(body)
            return
        if route.startswith("/api/runs/") and route.endswith("/report"):
            run_id = route[len("/api/runs/"):-len("/report")].strip("/")
            self._send_run_report(run_id)
            return
        if route.startswith("/api/runs/") and route.endswith("/repro"):
            run_id = route[len("/api/runs/"):-len("/repro")].strip("/")
            self._send_run_repro(run_id)
            return
        if route.startswith("/api/runs/") and route.endswith("/memory"):
            run_id = route[len("/api/runs/"):-len("/memory")].strip("/")
            self._send_run_memory(run_id)
            return
        if route == "/api/log":
            self._send_log()
            return
        if route == "/api/export":
            self._send_export()
            return
        if route == "/api/stub":
            self._send_stub()
            return
        self._send_json(404, {"error": "没有这个地址"})

    def _origin_allowed(self):
        origin = (self.headers.get("Origin") or "").strip()
        if not origin:
            return True
        host = (self.headers.get("Host") or "").strip().lower()
        parsed = urlparse(origin)
        origin_host = (parsed.netloc or "").strip().lower()
        return bool(origin_host) and origin_host == host

    def do_POST(self):
        if not self._host_allowed():
            self._send_json(403, {"error": "拒绝非法 Host 请求"})
            return
        route = urlparse(self.path).path
        if route.startswith("/api/") and not self._authorized():
            self._send_json(401, {"error": "缺少或无效的访问令牌"})
            return
        if route.startswith("/api/") and not self._origin_allowed():
            self._send_json(403, {"error": "拒绝跨站 POST 请求"})
            return
        if route == "/api/start":
            self._start()
            return
        if route == "/api/stop":
            session = self._session_from_query()
            if session is None:
                self._send_json(404, {"error": "没有这台设备的会话"})
                return
            self._send_json(200, session.stop())
            return
        if route == "/api/defects/status":
            self._update_defect_status()
            return
        if route == "/api/login-resume":
            self._send_login_resume()
            return
        if route == "/api/suite/start":
            self._start_suite_job()
            return
        if route == "/api/suite/stop":
            self._send_json(200, _server().SUITE_JOB.stop())
            return
        self._send_json(404, {"error": "没有这个地址"})

    def _session_from_query(self, create=False):
        """Return the session for ?udid=, or None when it is unknown/invalid (never another device's run)."""
        query = parse_qs(urlparse(self.path).query)
        udid = (query.get("udid") or [""])[0].strip()
        if udid and not is_target(udid):
            return None
        return _server().SESSIONS.for_udid(udid, create=create)

    def _send_runs(self):
        query = parse_qs(urlparse(self.path).query)
        raw_limit = (query.get("limit") or ["30"])[0]
        try:
            limit = max(1, min(int(raw_limit), 200))
        except ValueError:
            limit = 30
        self._send_json(200, {"runs": list_recent_runs(limit=limit)})

    def _send_run_report(self, run_id):
        try:
            payload = load_run_report(run_id)
        except ValueError as exc:
            self._send_json(400, {"error": str(exc)})
            return
        except FileNotFoundError as exc:
            self._send_json(404, {"error": str(exc)})
            return
        self._send_json(200, payload)

    def _send_suite_report_html(self, name):
        import re
        if not name or not re.fullmatch(r"(?:suite-report-[0-9A-Za-z_-]+|trend-report)\.html", name):
            self._send_json(400, {"error": "非法的报告文件名"})
            return
        target = _server()._rounds_root() / name
        if not target.is_file():
            self._send_json(404, {"error": f"找不到报告：{name}"})
            return
        body = target.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(body)

    def _send_visual_diff(self):
        query = parse_qs(urlparse(self.path).query)
        before_id = (query.get("before") or [""])[0].strip()
        after_id = (query.get("after") or [""])[0].strip()
        if not before_id or not after_id or not _server().RUN_ID_RE.match(before_id) or not _server().RUN_ID_RE.match(after_id):
            self._send_json(400, {"error": "需要合法的 before 与 after 运行 ID"})
            return
        root = _server()._rounds_root()
        before_dir = root / before_id
        after_dir = root / after_id
        if not before_dir.is_dir() or not after_dir.is_dir():
            self._send_json(404, {"error": "找不到指定的 before 或 after 运行目录"})
            return
        import visual_diff
        try:
            res = visual_diff.compare_rounds(before_dir, after_dir, out_html=after_dir / f"visual-diff-{before_id}.html")
            body = pathlib.Path(res["html_path"]).read_bytes()
        except (OSError, ValueError, RuntimeError) as exc:
            self._send_json(500, {"error": "生成视觉对比失败：%s" % exc})
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(body)

    def _read_json_body(self):
        """Read a small JSON object body; raises ValueError (mapped to HTTP 400) on any malformed input."""
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except (TypeError, ValueError):
            raise ValueError("Content-Length 不是整数")
        if length < 0:
            raise ValueError("Content-Length 不能为负数")
        if length > _server().START_BODY_LIMIT:
            raise ValueError("请求体过大")
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            raise ValueError("请求不是 JSON")
        if not isinstance(payload, dict):
            raise ValueError("请求必须是 JSON 对象")
        return payload

    def _update_defect_status(self):
        import defect_ledger
        try:
            data = self._read_json_body()
            sig = str(data.get("signature") or "").strip()
            new_status = str(data.get("status") or "").strip()
            updated = defect_ledger.set_defect_status(_server()._rounds_root() / "defect-ledger.json", sig, new_status)
        except (ValueError, KeyError, FileNotFoundError) as exc:
            self._send_json(400, {"error": str(exc)})
            return
        self._send_json(200, {"ok": True, "item": updated})

    def _start_suite_job(self):
        try:
            body = self._read_json_body()
            st = _server().SUITE_JOB.start(
                body.get("suite_file"),
                webhook=bool(body.get("notify")),
                all_devices=bool(body.get("all_devices", True)),
                retries=int(body.get("retries", 1)),
            )
        except (ValueError, TypeError, FileNotFoundError) as exc:
            self._send_json(400, {"error": str(exc)})
            return
        except RuntimeError as exc:
            self._send_json(409, {"error": str(exc)})
            return
        self._send_json(200, st)

    def _send_login_resume(self):
        import urllib.request
        # Only trust the local forward port registered by `cli.py run --pause-for-login`
        # (never accept an arbitrary port from the HTTP request body to prevent localhost SSRF).
        try:
            resume_path = pathlib.Path(RUN_DIR, "login-resume.json")
            info = json.loads(resume_path.read_text(encoding="utf-8"))
            ts = float(info.get("ts") or resume_path.stat().st_mtime)
            if time.time() - ts > 240.0:
                raise ValueError("login-resume state expired")
            port = int(info["local_port"])
            if port < 1 or port > 65535:
                raise ValueError("port out of range")
        except (OSError, ValueError, KeyError, TypeError):
            self._send_json(409, {"ok": False, "error": "当前没有处于等待登录的运行（需要 --pause-for-login）"})
            return
        req = urllib.request.Request(
            f"http://127.0.0.1:{port}/command",
            data=json.dumps({"act": "LOGIN_DONE"}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=2.0) as resp:
                self._send_json(200, {"ok": True, "status": resp.status, "port": port})
        except (OSError, ValueError) as exc:
            self._send_json(502, {"ok": False, "port": port, "error": "Runner 命令通道不可达：%s" % exc})

    def _send_run_memory(self, run_id):
        if not run_id or not _server().RUN_ID_RE.match(run_id):
            self._send_json(400, {"error": "无效的 run_id"})
            return
        round_dir = _server()._rounds_root() / run_id
        if not round_dir.is_dir():
            self._send_json(404, {"error": "找不到轮次 %s" % run_id})
            return
        import memory_diagnose
        self._send_json(200, memory_diagnose.diagnose_round(round_dir))

    def _send_run_repro(self, run_id):
        if not run_id or not _server().RUN_ID_RE.match(run_id):
            self._send_json(400, {"error": "无效的 run_id"})
            return
        round_dir = _server()._rounds_root() / run_id
        if not round_dir.is_dir():
            self._send_json(404, {"error": "找不到轮次 %s" % run_id})
            return
        try:
            cached = round_dir / "repro-report.html"
            inputs = [p for p in (round_dir / "device" / "peregrine-events.jsonl", round_dir / "device" / "peregrine-shots.zip") if p.is_file()]
            fresh = cached.is_file() and inputs and cached.stat().st_mtime >= max(p.stat().st_mtime for p in inputs)
            if not fresh:
                with getattr(_server(), "_REPRO_LOCK", REPRO_LOCK):  # one generation per process at a time; concurrent GETs reuse the result
                    fresh_again = cached.is_file() and cached.stat().st_mtime >= max((p.stat().st_mtime for p in inputs), default=0)
                    if not fresh_again:
                        generate_repro_report(round_dir)
            html_bytes = cached.read_bytes()
        except OSError as exc:
            self._send_json(500, {"error": "生成复现报告失败：%s" % exc})
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(html_bytes)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(html_bytes)

    def _send_devices(self):
        try:
            devices = _server().list_devices()
        except (RuntimeError, subprocess.TimeoutExpired) as exc:
            self._send_json(500, {"error": str(exc)})
            return
        body = _server().RUNNER.status()
        body["devices"] = devices
        self._send_json(200, body)

    def _authorized(self):
        expected = os.environ.get("PEREGRINE_LAUNCH_TOKEN") or ""
        if not expected:
            return True
        provided = self.headers.get("X-Peregrine-Token") or ""
        if not provided:
            auth = self.headers.get("Authorization") or ""
            if auth.startswith("Bearer "):
                provided = auth[7:].strip()
        if not provided:
            query = parse_qs(urlparse(self.path).query)
            provided = (query.get("token") or [""])[0]
        return hmac.compare_digest(provided.encode("utf-8"), expected.encode("utf-8"))

    def _send_apps(self):
        query = parse_qs(urlparse(self.path).query)
        udid = (query.get("udid") or [""])[0]
        if not is_target(udid):
            self._send_json(400, {"error": "无效的设备标识" if udid else "先选择一台设备"})
            return
        try:
            apps = _server().list_apps(udid)
        except (RuntimeError, subprocess.TimeoutExpired) as exc:
            self._send_json(500, {"error": str(exc)})
            return
        self._send_json(200, {"apps": apps})

    def _start(self):
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except (TypeError, ValueError):
            self._send_json(400, {"error": "Content-Length 不是整数"})
            return
        if length < 0:
            self._send_json(400, {"error": "Content-Length 不能为负数"})
            return
        if length > _server().START_BODY_LIMIT:
            self._send_json(413, {"error": "请求体过大"})
            return
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._send_json(400, {"error": "请求不是 JSON"})
            return
        if not isinstance(payload, dict):
            self._send_json(400, {"error": "请求必须是 JSON 对象"})
            return
        try:
            raw_udid = payload.get("udid")
            req_udid = raw_udid.strip() if isinstance(raw_udid, str) else ""
            if not is_target(req_udid):
                raise FieldError("device", "请先选择一台手机或已启动的模拟器")
            session = _server().SESSIONS.for_udid(req_udid)
            status = session.start(
                req_udid,
                payload.get("bundleId") or "",
                payload.get("duration"),
                payload.get("throttle"),
                payload.get("dataport"),
                payload.get("test") or "explore",
                payload.get("shots") or "off",
                payload.get("perf") is True,
            )
        except FieldError as exc:
            self._send_json(400, {"error": str(exc), "field": exc.field})
            return
        except (RuntimeError, subprocess.TimeoutExpired) as exc:
            self._send_json(400, {"error": str(exc)})
            return
        self._send_json(200, status)

    def _send_log(self):
        query = parse_qs(urlparse(self.path).query)
        download = (query.get("download") or [""])[0] in ("1", "true", "yes")
        session = self._session_from_query()
        if session is None:
            self._send_json(404, {"error": "没有这台设备的会话"})
            return
        if download:
            log_path = session.log_file_path()
            if log_path:
                headers_sent = False
                try:
                    with open(log_path, "rb") as handle:
                        remaining = os.fstat(handle.fileno()).st_size
                        headers_sent = True
                        self.send_response(200)
                        self.send_header("Content-Type", "text/plain; charset=utf-8")
                        self.send_header("Content-Length", str(remaining))
                        self.send_header("Content-Disposition", 'attachment; filename="peregrine-run.log"')
                        self.end_headers()
                        while remaining > 0:
                            chunk = handle.read(min(65536, remaining))
                            if not chunk:
                                break
                            self.wfile.write(chunk)
                            remaining -= len(chunk)
                    return
                except OSError:
                    if headers_sent:
                        return
        text = session.log_text(max_bytes=0 if download else _server().API_LOG_MAX_BYTES)
        data = text.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        if download:
            self.send_header("Content-Disposition", 'attachment; filename="peregrine-run.log"')
        self.end_headers()
        self.wfile.write(data)

    def _send_stub(self):
        query = parse_qs(urlparse(self.path).query)
        value = lambda key: (query.get(key) or [""])[0]
        try:
            req_udid = value("udid").strip()
            if not is_target(req_udid):
                raise FieldError("device", "请先选择一台手机或已启动的模拟器")
            check = _server().SESSIONS.for_udid(req_udid).check_stub(req_udid, value("bundleId"), value("dataport"))
        except FieldError as exc:
            self._send_json(400, {"error": str(exc), "field": exc.field})
            return
        except (RuntimeError, subprocess.TimeoutExpired) as exc:
            self._send_json(400, {"error": str(exc)})
            return
        self._send_json(200, check)

    def _send_export(self):
        try:
            session = self._session_from_query()
            if session is None:
                self._send_json(404, {"error": "没有这台设备的会话"})
                return
            stamp = session.export_stamp()
        except RuntimeError as exc:
            self._send_json(409, {"error": str(exc)})
            return
        with tempfile.TemporaryFile() as handle:
            try:
                write_export(stamp, handle)
            except OSError as exc:
                self._send_json(500, {"error": "打包失败：%s" % exc})
                return
            size = handle.tell()
            handle.seek(0)
            self.send_response(200)
            self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Length", str(size))
            self.send_header("Content-Disposition", 'attachment; filename="peregrine-run-%s.zip"' % stamp)
            self.end_headers()
            while True:
                block = handle.read(1 << 20)
                if not block:
                    break
                self.wfile.write(block)

    def _send_file(self, path, content_type):
        try:
            with open(path, "rb") as handle:
                data = handle.read()
        except OSError:
            self._send_json(500, {"error": "页面文件打不开"})
            return
        token = os.environ.get("PEREGRINE_LAUNCH_TOKEN") or ""
        client_host = (self.client_address[0] if getattr(self, "client_address", None) else "")
        if token and content_type.startswith("text/html") and client_host in ("127.0.0.1", "::1"):
            meta = ('<meta name="peregrine-token" content="%s">' % html.escape(token, quote=True)).encode("utf-8")
            data = data.replace(b"</head>", meta + b"</head>", 1)
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(data)

    def _send_json(self, status, payload):
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt, *args):
        return


class BoundedHTTPServer(ThreadingHTTPServer):
    """ThreadingHTTPServer with a bounded worker semaphore to prevent thread explosion."""

    daemon_threads = True
    max_concurrent_requests = 32

    def __init__(self, server_address, RequestHandlerClass, bind_and_activate=True):
        self._request_slots = threading.BoundedSemaphore(self.max_concurrent_requests)
        super().__init__(server_address, RequestHandlerClass, bind_and_activate=bind_and_activate)

    def process_request(self, request, client_address):
        if not self._request_slots.acquire(blocking=False):
            try:
                body = b'{"error":"server busy, retry later"}'
                request.sendall(
                    b"HTTP/1.1 503 Service Unavailable\r\n"
                    b"Content-Type: application/json; charset=utf-8\r\n"
                    + ("Content-Length: %d\r\n" % len(body)).encode("ascii")
                    + b"Connection: close\r\n\r\n"
                    + body
                )
            except OSError:
                pass
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except (RuntimeError, OSError):
            self._request_slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._request_slots.release()




def run_server():
    _server().tool_path()
    os.makedirs(_server().RUN_DIR, exist_ok=True)
    host, port = _server().listen_address()
    # noinspection PyTypeChecker
    server = BoundedHTTPServer((host, port), Handler)
    local = "http://127.0.0.1:%s/" % port
    print("Peregrine 启动页 %s（%s）" % (local, _server().backend()), flush=True)
    if host not in ("127.0.0.1", "::1"):
        lan = _server().lan_address()
        if lan:
            print("局域网 %s" % ("http://%s:%s/" % (lan, port)), flush=True)
        elif host == "0.0.0.0":
            print("局域网 http://<本机局域网地址>:%s/" % port, flush=True)
        else:
            print("局域网 %s" % ("http://%s:%s/" % (host, port)), flush=True)
        if not (os.environ.get("PEREGRINE_LAUNCH_TOKEN") or "").strip():
            print("安全提示：当前监听局域网且未设置 PEREGRINE_LAUNCH_TOKEN，建议设置鉴权口令或使用 PEREGRINE_LAUNCH_HOST=127.0.0.1", flush=True)
    skip_browser = os.environ.get("PEREGRINE_LAUNCH_NO_BROWSER")
    if skip_browser != "1":
        threading.Timer(0.4, lambda: webbrowser.open(local)).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n启动页已关闭")
    finally:
        server.server_close()
