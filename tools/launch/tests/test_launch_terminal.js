// Offline UI checks against the full launch script; no browser, network or timers.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const elements = new Map();
function element(selector) {
  if (!elements.has(selector)) {
    elements.set(selector, {
      value: "", selectedOptions: [], options: [], textContent: "",
      classList: { toggle() {} }, addEventListener() {}, setAttribute() {},
      scrollHeight: 0, scrollTop: 0, clientHeight: 0
    });
  }
  return elements.get(selector);
}
const context = vm.createContext({
  document: { querySelector: element },
  fetch: () => new Promise(() => {}),
  setInterval() {}, setTimeout() {}
});
vm.runInContext(fs.readFileSync(path.join(__dirname, "../web/launch.js"), "utf8"), context);
function apply(data) {
  context.data = data;
  vm.runInContext("applyStatus(data)", context);
  return element("#status").textContent;
}

const base = { test: "explore", exitCode: 0, evidence: "complete" };
assert.equal(apply(base), "这一轮已结束"); // Legacy response, no terminal fields.
for (const [reason, text] of [
  ["paywall_exit_exhausted", "付费墙退出预算耗尽"],
  ["paywall_exit_unverified", "付费墙退出未确认"],
  ["image_preview_exhausted", "大图退出预算耗尽"]
]) {
  // Same exit code as the previous status must still refresh terminal semantics.
  assert.match(apply({ ...base, outcome: "blocked", task_end_result: reason, end_reason: reason }), new RegExp(text));
  assert.match(element("#status").textContent, /探索阻塞，提前终止/);
  assert.equal(element("#status-row").className, "status-row warn");
}
assert.match(apply({ ...base, outcome: "blocked", end_reason: "paywall_exit_unverified", evidence: "incomplete", exitCode: 74 }), /结果采集不完整/);
for (const reason of ["duration", "exploration_exhausted"]) {
  assert.equal(apply({ ...base, outcome: "passed", end_reason: reason }), "这一轮已结束");
}
assert.equal(apply(base), "这一轮已结束");
assert.equal(apply({ ...base, test: "check" }), "通信检查通过"); // Same exit, no terminal fields in either response.
assert.match(apply({ ...base, outcome: "failed", exitCode: 65 }), /这一轮已停止，退出码 65/);
assert.match(
  apply({
    ...base,
    outcome: "failed",
    exitCode: 65,
    diagnostics: {
      blocker: "system_automation_gate",
      blocker_message: "真机自动化模式（Automation Mode）授权超时或被系统阻断"
    }
  }),
  /这一轮已停止，退出码 65：真机自动化模式（Automation Mode）授权超时或被系统阻断/
);
assert.equal(element("#status-row").className, "status-row error");
assert.match(
  apply({ ...base, outcome: "passed", exitCode: 0, diagnostics: { over_budget_actions: 2 } }),
  /这一轮已结束（期间有 2 个动作超预算未返回）/
);
assert.equal(element("#status-row").className, "status-row warn");
assert.match(
  apply({ ...base, running: true, diagnostics: { over_budget_actions: 1 } }),
  /测试进行中（检测到 1 个动作超预算未返回）/
);
assert.equal(element("#status-row").className, "status-row warn");
assert.equal(apply({ ...base, test: "check", outcome: "passed" }), "通信检查通过");
assert.equal(apply({ ...base, collecting: true, outcome: "blocked" }), "正在收集设备结果和崩溃日志");
assert.equal(apply({ ...base, running: true }), "测试进行中");

// Out-of-order /api/status responses must never let an older response overwrite a newer state.
(async () => {
  const resolvers = [];
  const seqContext = vm.createContext({
    document: { querySelector: element },
    fetch: (url) => new Promise((resolve) => {
      if (url === "/api/status") {
        resolvers.push(resolve);
      }
    }),
    setInterval() {}, setTimeout() {}
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "../web/launch.js"), "utf8"), seqContext);
  const older = vm.runInContext("refreshStatus()", seqContext);
  const newer = vm.runInContext("refreshStatus()", seqContext);
  const makeResp = (payload) => ({
    ok: true,
    status: 200,
    headers: { get: () => "application/json" },
    json: async () => payload,
    text: async () => JSON.stringify(payload)
  });
  // Newer request resolves first with running: true.
  resolvers[resolvers.length - 1](makeResp({ ...base, running: true }));
  await newer;
  assert.equal(element("#start").disabled, true);
  assert.equal(element("#status").textContent, "测试进行中");
  // Older request resolves second with stale running: false -> must be ignored.
  resolvers[resolvers.length - 2](makeResp({ ...base, running: false, exitCode: 0 }));
  await older;
  assert.equal(element("#start").disabled, true);
  assert.equal(element("#status").textContent, "测试进行中");

  // Token forwarding via <meta name="peregrine-token"> and ?token= query.
  const tokenCalls = [];
  const clickedHrefs = [];
  const tokenElements = new Map();
  function tokenElement(selector) {
    if (selector === 'meta[name="peregrine-token"]') {
      return { content: "tok-meta-42" };
    }
    if (!tokenElements.has(selector)) {
      tokenElements.set(selector, {
        value: "", selectedOptions: [], options: [], textContent: "",
        classList: { toggle() {} }, addEventListener() {}, setAttribute() {},
        scrollHeight: 0, scrollTop: 0, clientHeight: 0
      });
    }
    return tokenElements.get(selector);
  }
  const tokenCtx = vm.createContext({
    document: {
      querySelector: tokenElement,
      createElement: () => ({ href: "", click() { clickedHrefs.push(this.href); }, remove() {} }),
      body: { appendChild() {} }
    },
    fetch: (url, opts) => {
      tokenCalls.push({ url, opts });
      return Promise.resolve(makeResp({ ...base, running: false, devices: [] }));
    },
    setInterval() {}, setTimeout() {}
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "../web/launch.js"), "utf8"), tokenCtx);
  await vm.runInContext("refreshStatus()", tokenCtx);
  assert.ok(tokenCalls.some((c) => c.url === "/api/status" && c.opts && c.opts.headers && c.opts.headers["X-Peregrine-Token"] === "tok-meta-42"));
  vm.runInContext('download("/api/log?download=1"); download("/api/export");', tokenCtx);
  assert.equal(clickedHrefs[0], "/api/log?download=1&token=tok-meta-42");
  assert.equal(clickedHrefs[1], "/api/export?token=tok-meta-42");

  // Query-string ?token= fallback when no meta tag is injected (e.g. remote LAN browser).
  const queryCalls = [];
  const queryCtx = vm.createContext({
    document: { querySelector: element },
    location: { search: "?token=tok-lan-99" },
    URLSearchParams,
    fetch: (url, opts) => {
      queryCalls.push({ url, opts });
      return Promise.resolve(makeResp({ ...base, running: false, devices: [] }));
    },
    setInterval() {}, setTimeout() {}
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "../web/launch.js"), "utf8"), queryCtx);
  await vm.runInContext("refreshStatus()", queryCtx);
  assert.ok(queryCalls.some((c) => c.url === "/api/status" && c.opts && c.opts.headers && c.opts.headers["X-Peregrine-Token"] === "tok-lan-99"));

  console.log("launch terminal UI checks passed");
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
