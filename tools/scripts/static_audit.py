#!/usr/bin/env python3
"""Peregrine 静态走查。

检查仓库根下的主机工具、启动页脚本和 Peregrine 源码：
- 禁区：Fastbot 闭源库、GCDWebServer / OpenCV / TinyXML / WebDriverAgent 重新接入
- 边界：behavior 不引入 UIKit / XCTest；runner / behavior 根目录不放类
- 工程：共享 pbxproj 不写 DEVELOPMENT_TEAM；Bundle ID 保持现名
- 插桩：stub HTTP 只绑回环地址
- 主机：Unix API 调用附近要有 Windows 分支
- Python AST：语法、不可达代码、未使用局部变量等
- 启动页 JS：有 node 时做语法检查

默认不把已知封板项当成 --strict 失败：私有 XCTest、超长文件、宽泛 except。
这些仍会打印出来，便于提交前查阅。

Usage:
  python tools/scripts/static_audit.py
  python tools/scripts/static_audit.py --strict
  python tools/scripts/static_audit.py --include-tests --show-broad-except
"""

from __future__ import annotations

import argparse
import ast
import re
import shutil
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parents[2]
SKIP_DIR_NAMES = {
    ".git",
    ".venv",
    "__pycache__",
    "Pods",
    "DerivedData",
    "node_modules",
    ".local",
    ".run",
    "xcuserdata",
    "build",
    "decompiled",
    ".agents",
    ".cursor",
    ".idea",
}
LINE_WARN_THRESHOLD = 800
LINE_LONG_THRESHOLD = 1000
ALLOWED_BUNDLE_IDS = {
    "com.eternalengine.PeregrineRunner",
    "com.eternalengine.stub",
    "com.eternalengine.PeregrineBenchApp",
}
RUNNER_DIRS = {"run", "screen", "gate", "record", "network", "resources"}
BEHAVIOR_DIRS = {"session", "screen", "strategy", "operate", "scene", "flow", "result", "config"}
BEHAVIOR_ROOT_ALLOW = {"PGBehavior.h"}
HOST_UNIX_MARKERS = (
    'os.name == "nt"',
    "os.name == 'nt'",
    'os.name != "nt"',
    "os.name != 'nt'",
    'hasattr(os, "killpg")',
    "hasattr(os, 'killpg')",
    "pty is not None",
    "if pty is not None",
)

_REDUNDANT_PAREN_RE = re.compile(r"^\s*(?:if|elif|while)\s+\([^()]*\)\s*:\s*$")
_TEAM_RE = re.compile(r"DEVELOPMENT_TEAM\s*=\s*\"([^\"]*)\"")
_BUNDLE_RE = re.compile(r"PRODUCT_BUNDLE_IDENTIFIER\s*=\s*([^;]+);")
_SECRET_RES = (
    re.compile(r"BEGIN (?:RSA |OPENSSH |EC )?PRIVATE KEY"),
    re.compile(r"\bAKIA[0-9A-Z]{16}\b"),
    re.compile(r"\bghp_[A-Za-z0-9]{20,}\b"),
    re.compile(r"\bglpat-[A-Za-z0-9_\-]{20,}\b"),
    re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"),
)
_FORBIDDEN_DEP_RES = (
    ("FastbotLib", re.compile(r"\bFastbotLib\b")),
    ("fastbot_native", re.compile(r"\bfastbot_native\b")),
    ("fastbot_cv", re.compile(r"\bfastbot_cv\b")),
    ("GCDWebServer", re.compile(r"""(?:pod|dependency)\s+['"]GCDWebServer['"]|#\s*import\s*[<"]GCDWebServer""")),
    ("OpenCV", re.compile(r"""(?:pod|dependency)\s+['"]OpenCV|#\s*import\s*[<"](?:opencv2/|OpenCV)""")),
    ("TinyXML", re.compile(r"""(?:pod|dependency)\s+['"]TinyXML|#\s*import\s*[<"]tinyxml""", re.I)),
    ("WebDriverAgent", re.compile(r"""(?:pod|dependency)\s+['"]WebDriverAgent['"]|#\s*import\s*[<"]WebDriverAgent""")),
)
_BEHAVIOR_UI_RE = re.compile(
    r"""(?:#\s*import\s*[<"](?:UIKit|XCTest|WebKit)(?:/[^>"]+)?[>"]|@import\s+(?:UIKit|XCTest|WebKit)\b)"""
)
_PRIVATE_XCTEST_RE = re.compile(
    r"""(?:dlsym\s*\([^)]*_XCT|_XCTApplicationStateTimeout|_XCTSetApplicationStateTimeout)"""
)
_STRICT_FAIL_CATEGORIES = frozenset(
    {
        "SYNTAX",
        "JS_SYNTAX",
        "FORBIDDEN_DEP",
        "BEHAVIOR_UIKIT",
        "DEVELOPMENT_TEAM",
        "BUNDLE_ID",
        "COMPONENT_ROOT",
        "STUB_BIND",
        "SECRET",
    }
)
_INFO_SUMMARY_CATEGORIES = frozenset({"BROAD_EXCEPT"})


def relpath(path: Path, root: Path) -> str:
    return str(path.relative_to(root)).replace("\\", "/")


def skip_path(path: Path, root: Path) -> bool:
    try:
        parts = path.relative_to(root).parts
    except ValueError:
        parts = path.parts
    return any(part in SKIP_DIR_NAMES for part in parts)


def iter_files(root: Path, bases: list[Path], suffixes: set[str]) -> list[Path]:
    files: list[Path] = []
    for base in bases:
        if not base.exists():
            continue
        if base.is_file():
            if base.suffix in suffixes and not skip_path(base, root):
                files.append(base)
            continue
        for path in sorted(base.rglob("*")):
            if path.is_file() and path.suffix in suffixes and not skip_path(path, root):
                files.append(path)
    return files


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="ignore")


def host_python_files(root: Path, include_tests: bool) -> list[Path]:
    bases = [
        root / "tools" / "launch",
        root / "tools" / "crash",
        root / "tools" / "vision",
        root / "tools" / "scripts",
    ]
    files = iter_files(root, bases, {".py"})
    if include_tests:
        return files
    return [path for path in files if "/tests/" not in relpath(path, root)]


def objc_files(root: Path) -> list[Path]:
    return iter_files(root, [root / "Peregrine"], {".h", ".m", ".mm"})


def scan_line_limits(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    files = host_python_files(root, include_tests=False)
    files += objc_files(root)
    files += iter_files(root, [root / "tools" / "launch" / "web"], {".js"})
    files += iter_files(root, [root / "tools" / "vision"], {".swift"})
    for path in files:
        line_count = len(read_text(path).splitlines())
        rel = relpath(path, root)
        if line_count > LINE_LONG_THRESHOLD:
            findings.append(("LINE_LIMIT_LONG", line_count, f"{rel}: {line_count} 行 (> {LINE_LONG_THRESHOLD})"))
        elif line_count >= LINE_WARN_THRESHOLD:
            findings.append(("LINE_LIMIT_WARN", line_count, f"{rel}: {line_count} 行 (>= {LINE_WARN_THRESHOLD})"))
    return findings


def scan_py_file(path: Path, root: Path) -> list[tuple[str, int, str]]:
    rel = relpath(path, root)
    is_test_file = "/tests/" in rel
    src = read_text(path)
    lines = src.splitlines()
    findings: list[tuple[str, int, str]] = []

    try:
        tree = ast.parse(src, filename=rel)
    except SyntaxError as exc:
        return [("SYNTAX", exc.lineno or 1, f"{rel}:{exc.lineno or 1} {exc.msg}")]

    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom) and node.module:
            for alias in node.names:
                if alias.name.startswith("_") and not alias.name.startswith("__"):
                    cat = "TEST_PROTECTED_IMPORT" if is_test_file else "PROTECTED_IMPORT"
                    findings.append(
                        (cat, node.lineno, f"{rel}:{node.lineno} 从 '{node.module}' 导入了受保护名 '{alias.name}'")
                    )

    def check_stmts(stmts: list[ast.stmt]) -> None:
        terminated = False
        for stmt in stmts:
            if terminated:
                findings.append(("UNREACHABLE", stmt.lineno, f"{rel}:{stmt.lineno} 不可达 {type(stmt).__name__}"))
                break
            if isinstance(stmt, (ast.Return, ast.Raise, ast.Break, ast.Continue)):
                terminated = True
        for stmt in stmts:
            for field in ("body", "orelse", "finalbody"):
                sub = getattr(stmt, field, None)
                if isinstance(sub, list) and sub and isinstance(sub[0], ast.stmt):
                    check_stmts(sub)
            if isinstance(stmt, ast.Try):
                for handler in stmt.handlers:
                    check_stmts(handler.body)

    check_stmts(tree.body)

    for lineno, line in enumerate(lines, 1):
        if _REDUNDANT_PAREN_RE.match(line) and " and " not in line and " or " not in line:
            findings.append(("REDUNDANT_PAREN", lineno, f"{rel}:{lineno} {line.strip()}"))

    def check_function(fn: ast.FunctionDef | ast.AsyncFunctionDef, outer_names: set[str]) -> None:
        local_stores: dict[str, int] = {}
        declared_nonlocal_or_global: set[str] = set()
        param_names: set[str] = {a.arg for a in fn.args.args + fn.args.kwonlyargs + fn.args.posonlyargs}
        if fn.args.vararg:
            param_names.add(fn.args.vararg.arg)
        if fn.args.kwarg:
            param_names.add(fn.args.kwarg.arg)

        def collect_direct_nodes(stmt_list: list[ast.stmt]) -> None:
            for stmt in stmt_list:
                if isinstance(stmt, (ast.FunctionDef, ast.AsyncFunctionDef)):
                    check_function(stmt, outer_names | param_names | set(local_stores.keys()))
                    continue
                if isinstance(stmt, ast.ClassDef):
                    continue
                if isinstance(stmt, (ast.Nonlocal, ast.Global)):
                    declared_nonlocal_or_global.update(stmt.names)
                    continue

                stack: list[ast.AST] = [stmt]
                while stack:
                    cur = stack.pop()
                    if isinstance(cur, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and cur is not stmt:
                        if isinstance(cur, (ast.FunctionDef, ast.AsyncFunctionDef)):
                            check_function(cur, outer_names | param_names | set(local_stores.keys()))
                        continue
                    if isinstance(cur, (ast.Nonlocal, ast.Global)):
                        declared_nonlocal_or_global.update(cur.names)
                    elif isinstance(cur, ast.Name) and isinstance(cur.ctx, ast.Store):
                        if not cur.id.startswith("_"):
                            local_stores.setdefault(cur.id, cur.lineno)
                    elif isinstance(cur, ast.ExceptHandler) and cur.name:
                        if cur.name in outer_names:
                            findings.append(
                                ("SHADOW_OUTER", cur.lineno, f"{rel}:{cur.lineno} except '{cur.name}' 遮蔽了外层名字")
                            )
                        local_stores.setdefault(cur.name, cur.lineno)
                    stack.extend(ast.iter_child_nodes(cur))

        collect_direct_nodes(fn.body)

        all_loads_in_subtree = {
            sub.id for sub in ast.walk(fn) if isinstance(sub, ast.Name) and isinstance(sub.ctx, ast.Load)
        }
        for name, var_line in local_stores.items():
            if name in declared_nonlocal_or_global:
                continue
            if name not in all_loads_in_subtree and name not in param_names:
                findings.append(("UNUSED_LOCAL", var_line, f"{rel}:{var_line} {fn.name}() 未使用局部变量 '{name}'"))

        if outer_names:
            for name, var_line in local_stores.items():
                if name in outer_names and name not in param_names and name not in declared_nonlocal_or_global:
                    findings.append(
                        ("SHADOW_OUTER", var_line, f"{rel}:{var_line} {fn.name}() 中的 '{name}' 遮蔽了外层作用域")
                    )

    for node in tree.body:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            check_function(node, set())
        elif isinstance(node, ast.ClassDef):
            for item in node.body:
                if isinstance(item, (ast.FunctionDef, ast.AsyncFunctionDef)):
                    check_function(item, set())

    for node in ast.walk(tree):
        if isinstance(node, ast.ExceptHandler):
            if node.type is None or (isinstance(node.type, ast.Name) and node.type.id == "Exception"):
                findings.append(("BROAD_EXCEPT", node.lineno, f"{rel}:{node.lineno} 宽泛 except"))

    return findings


def scan_forbidden_deps(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    files = [
        root / "Peregrine" / "Podfile",
        root / "Peregrine" / "peregrine.podspec",
        root / "Peregrine" / "peregrine-stub.podspec",
        root / "Package.swift",
        root / "Peregrine" / "Peregrine.xcodeproj" / "project.pbxproj",
    ]
    files += objc_files(root)
    for path in files:
        if not path.is_file():
            continue
        rel = relpath(path, root)
        hash_comment = path.suffix in {".py", ".podspec", ".rb"} or path.name in {"Podfile", "Package.swift"}
        for lineno, line in enumerate(read_text(path).splitlines(), 1):
            stripped = line.strip()
            if stripped.startswith("//") or stripped.startswith("*") or stripped.startswith("/*"):
                continue
            if hash_comment and stripped.startswith("#"):
                continue
            for name, pattern in _FORBIDDEN_DEP_RES:
                if pattern.search(line):
                    findings.append(("FORBIDDEN_DEP", lineno, f"{rel}:{lineno} 出现禁区依赖 {name}"))
    return findings


def scan_behavior_uikit(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    for path in iter_files(root, [root / "Peregrine" / "peregrine-behavior"], {".h", ".m", ".mm"}):
        rel = relpath(path, root)
        for lineno, line in enumerate(read_text(path).splitlines(), 1):
            if _BEHAVIOR_UI_RE.search(line):
                findings.append(("BEHAVIOR_UIKIT", lineno, f"{rel}:{lineno} behavior 引入了 UIKit / XCTest / WebKit"))
    return findings


def scan_component_layout(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    runner = root / "Peregrine" / "peregrine-runner"
    behavior = root / "Peregrine" / "peregrine-behavior"
    if runner.is_dir():
        for path in sorted(runner.iterdir()):
            if path.is_file() and path.suffix in {".h", ".m", ".mm"}:
                findings.append(("COMPONENT_ROOT", 1, f"{relpath(path, root)} 类文件应放进 runner 子目录"))
        for path in iter_files(root, [runner], {".h", ".m", ".mm"}):
            parts = path.relative_to(runner).parts
            if len(parts) < 2 or parts[0] not in RUNNER_DIRS:
                findings.append(("COMPONENT_ROOT", 1, f"{relpath(path, root)} 不在 runner 职责子目录中"))
    if behavior.is_dir():
        for path in sorted(behavior.iterdir()):
            if path.is_file() and path.suffix in {".h", ".m", ".mm"} and path.name not in BEHAVIOR_ROOT_ALLOW:
                findings.append(("COMPONENT_ROOT", 1, f"{relpath(path, root)} 类文件应放进 behavior 子目录"))
        for path in iter_files(root, [behavior], {".h", ".m", ".mm"}):
            parts = path.relative_to(behavior).parts
            if parts == ("PGBehavior.h",):
                continue
            if len(parts) < 2 or parts[0] not in BEHAVIOR_DIRS:
                findings.append(("COMPONENT_ROOT", 1, f"{relpath(path, root)} 不在 behavior 职责子目录中"))
    return findings


def scan_pairing(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    bases = [
        root / "Peregrine" / "peregrine-runner",
        root / "Peregrine" / "peregrine-behavior",
        root / "Peregrine" / "peregrine-stub",
    ]
    headers = iter_files(root, bases, {".h"})
    sources = {path.with_suffix("") for path in iter_files(root, bases, {".m", ".mm"})}
    for header in headers:
        if header.name == "PGBehavior.h":
            continue
        if header.with_suffix("") not in sources:
            findings.append(("UNPAIRED_HEADER", 1, f"{relpath(header, root)} 没有成对的 .m"))
    return findings


def scan_project_identity(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    pbx = root / "Peregrine" / "Peregrine.xcodeproj" / "project.pbxproj"
    if not pbx.is_file():
        findings.append(("BUNDLE_ID", 1, "找不到 Peregrine/Peregrine.xcodeproj/project.pbxproj"))
        return findings
    text = read_text(pbx)
    rel = relpath(pbx, root)
    for lineno, line in enumerate(text.splitlines(), 1):
        match = _TEAM_RE.search(line)
        if match and match.group(1).strip():
            findings.append(("DEVELOPMENT_TEAM", lineno, f"{rel}:{lineno} 共享工程写入了 DEVELOPMENT_TEAM"))
        bundle = _BUNDLE_RE.search(line)
        if bundle:
            value = bundle.group(1).strip().strip('"')
            if value not in ALLOWED_BUNDLE_IDS:
                findings.append(("BUNDLE_ID", lineno, f"{rel}:{lineno} 未登记的 Bundle ID {value}"))
    found = {item.strip().strip('"') for item in _BUNDLE_RE.findall(text)}
    for expected in ("com.eternalengine.PeregrineRunner", "com.eternalengine.stub"):
        if expected not in found:
            findings.append(("BUNDLE_ID", 1, f"{rel} 缺少 Bundle ID {expected}"))
    runner = root / "Peregrine" / "PeregrineRunner" / "PeregrineRunner.m"
    if runner.is_file():
        src = read_text(runner)
        for name in ("testPeregrine", "testPingNetwork"):
            if name not in src:
                findings.append(("BUNDLE_ID", 1, f"{relpath(runner, root)} 缺少 {name}"))
    return findings


def scan_stub_bind(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    server = root / "Peregrine" / "peregrine-stub" / "transport" / "PGStubServer.m"
    stub = root / "Peregrine" / "peregrine-stub" / "stub.m"
    if server.is_file() and "INADDR_LOOPBACK" not in read_text(server):
        findings.append(("STUB_BIND", 1, f"{relpath(server, root)} 未绑定 INADDR_LOOPBACK"))
    if stub.is_file():
        src = read_text(stub)
        if 'environment][@"stubPort"]' not in src and "stubPort" not in src:
            findings.append(("STUB_BIND", 1, f"{relpath(stub, root)} 未按 stubPort 决定是否监听"))
        if "INADDR_ANY" in src:
            findings.append(("STUB_BIND", 1, f"{relpath(stub, root)} 出现了 INADDR_ANY"))
    return findings


def scan_private_xctest(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    for path in objc_files(root):
        rel = relpath(path, root)
        if "/tests/" in rel or "PeregrineBenchApp/" in rel:
            continue
        for lineno, line in enumerate(read_text(path).splitlines(), 1):
            if _PRIVATE_XCTEST_RE.search(line):
                findings.append(("PRIVATE_XCTEST", lineno, f"{rel}:{lineno} 使用了私有 XCTest 符号"))
    return findings


def scan_host_unix(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    for path in host_python_files(root, include_tests=False):
        rel = relpath(path, root)
        if rel == "tools/scripts/static_audit.py":
            continue
        lines = read_text(path).splitlines()
        for index, line in enumerate(lines):
            stripped = line.strip()
            if stripped.startswith("#"):
                continue
            if "os.killpg(" not in line and "os.getpgid(" not in line:
                continue
            start = max(0, index - 20)
            end = min(len(lines), index + 8)
            window = "\n".join(lines[start:end])
            if any(marker in window for marker in HOST_UNIX_MARKERS):
                continue
            findings.append(
                ("HOST_UNIX", index + 1, f"{rel}:{index + 1} Unix 进程组调用附近没有 Windows 分支")
            )
    return findings


def scan_secrets(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    bases = [
        root / "tools" / "launch",
        root / "tools" / "crash",
        root / "tools" / "vision",
        root / "tools" / "scripts",
        root / "Peregrine",
        root / "README.md",
        root / "README_en.md",
    ]
    files = iter_files(root, bases, {".py", ".m", ".h", ".js", ".json", ".yml", ".md", ".plist"})
    for path in files:
        rel = relpath(path, root)
        if "/tests/" in rel or "/fixtures/" in rel:
            continue
        for lineno, line in enumerate(read_text(path).splitlines(), 1):
            for pattern in _SECRET_RES:
                if pattern.search(line):
                    findings.append(("SECRET", lineno, f"{rel}:{lineno} 疑似写入了密钥或令牌"))
                    break
    return findings


def scan_js(root: Path) -> list[tuple[str, int, str]]:
    findings: list[tuple[str, int, str]] = []
    node = shutil.which("node")
    files = iter_files(root, [root / "tools" / "launch" / "web"], {".js"})
    if not files:
        return findings
    if not node:
        findings.append(("JS_SKIPPED", 1, "本机没有 node，跳过启动页 JS 语法检查"))
        return findings
    for path in files:
        completed = subprocess.run(
            [node, "--check", str(path)],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            encoding="utf-8",
            errors="replace",
            check=False,
        )
        if completed.returncode != 0:
            detail = (completed.stdout or "syntax error").strip().splitlines()[-1]
            findings.append(("JS_SYNTAX", 1, f"{relpath(path, root)} {detail}"))
    return findings


def collect_findings(root: Path, include_tests: bool) -> tuple[dict[str, list[str]], dict[str, int]]:
    by_cat: dict[str, list[str]] = defaultdict(list)

    def add(items: list[tuple[str, int, str]]) -> None:
        for cat, _line, msg in items:
            by_cat[cat].append(msg)

    add(scan_line_limits(root))
    py_files = host_python_files(root, include_tests=include_tests)
    for py_file in py_files:
        add(scan_py_file(py_file, root))
    add(scan_forbidden_deps(root))
    add(scan_behavior_uikit(root))
    add(scan_component_layout(root))
    add(scan_pairing(root))
    add(scan_project_identity(root))
    add(scan_stub_bind(root))
    add(scan_private_xctest(root))
    add(scan_host_unix(root))
    add(scan_secrets(root))
    add(scan_js(root))
    counts = {
        "python": len(py_files),
        "objc": len(objc_files(root)),
        "js": len(iter_files(root, [root / "tools" / "launch" / "web"], {".js"})),
    }
    return by_cat, counts


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")

    parser = argparse.ArgumentParser(description="Peregrine 静态走查")
    parser.add_argument("--root", type=Path, default=DEFAULT_ROOT, help="仓库根目录")
    parser.add_argument("--include-tests", action="store_true", help="同时扫描 tools/launch/tests 的 Python")
    parser.add_argument("--show-broad-except", action="store_true", help="列出宽泛 except 的位置")
    parser.add_argument("--strict", action="store_true", help="出现高严重度问题时以 1 退出")
    args = parser.parse_args()

    root = args.root.resolve()
    by_cat, counts = collect_findings(root, include_tests=args.include_tests)

    if not by_cat:
        print("未发现问题。")
    for cat in sorted(by_cat.keys()):
        items = by_cat[cat]
        if cat in _INFO_SUMMARY_CATEGORIES and not args.show_broad_except:
            print(f"\n=== {cat} ({len(items)}，加 --show-broad-except 列出) ===")
            continue
        print(f"\n=== {cat} ({len(items)}) ===")
        for item in items[:50]:
            print(" ", item)
        if len(items) > 50:
            print(f"  ... 另有 {len(items) - 50} 条")

    strict_hits = sum(len(by_cat.get(cat, [])) for cat in _STRICT_FAIL_CATEGORIES)
    total = sum(len(items) for items in by_cat.values())
    print(
        "\n扫描 Python {python} 个、ObjC {objc} 个、JS {js} 个 | STRICT {strict} | 合计 {total}".format(
            python=counts["python"],
            objc=counts["objc"],
            js=counts["js"],
            strict=strict_hits,
            total=total,
        )
    )
    return 1 if (args.strict and strict_hits > 0) else 0


if __name__ == "__main__":
    sys.exit(main())
