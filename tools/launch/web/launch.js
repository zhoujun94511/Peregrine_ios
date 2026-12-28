const device = document.querySelector("#device");
const bundle = document.querySelector("#bundle");
const bundleFilter = document.querySelector("#bundle-filter");
const duration = document.querySelector("#duration");
const throttle = document.querySelector("#throttle");
const dataport = document.querySelector("#dataport");
const shots = document.querySelector("#shots");
const perf = document.querySelector("#perf");
const start = document.querySelector("#start");
const stop = document.querySelector("#stop");
const check = document.querySelector("#check");
const stubCheck = document.querySelector("#stub-check");
const dataportNote = document.querySelector("#dataport-note");
const refresh = document.querySelector("#refresh");
const status = document.querySelector("#status");
const statusRow = document.querySelector("#status-row");
const log = document.querySelector("#log");
const logPane = document.querySelector(".log-pane");
const copyLog = document.querySelector("#copy-log");
const exportLog = document.querySelector("#export-log");
const exportRun = document.querySelector("#export-run");
const deviceMeta = document.querySelector("#device-meta");

const LIMITS = {
  duration: [1, 10080],
  throttle: [1, 60000],
  dataport: [0, 65535]
};

let savedBundle = "";
let savedUdid = "";
let allApps = [];
let prefsLoaded = false;
let shownExit = null;
let appsRequest = 0;
let statusRequest = 0;
let statusKind = "idle";
const STATUS_POLL_ACTIVE_MS = 1000;
const STATUS_POLL_IDLE_MS = 3000;

function setStatus(text, kind) {
  status.textContent = text || "等待开始";
  statusKind = kind || "idle";
  statusRow.className = "status-row " + statusKind;
}

function setLog(text) {
  const content = text || "";
  log.textContent = content;
  logPane.classList.toggle("has-log", content.length > 0);
}

function setFieldError(id, message) {
  const control = document.querySelector("#" + id);
  const error = document.querySelector("#" + id + "-error");
  error.textContent = message || "";
  control.classList.toggle("invalid", Boolean(message));
  control.setAttribute("aria-invalid", message ? "true" : "false");
}

function setNote(text, kind) {
  dataportNote.textContent = text || "";
  dataportNote.className = "field-note" + (kind ? " " + kind : "");
}

function integerInRange(raw, low, high) {
  const text = String(raw == null ? "" : raw).trim();
  if (!/^\d+$/.test(text)) {
    return null;
  }
  const value = Number(text);
  if (!Number.isSafeInteger(value) || value < low || value > high) {
    return null;
  }
  return value;
}

function problems() {
  const errors = {};
  if (!device.value) {
    errors.device = "先选择一台设备";
  }
  if (!bundle.value) {
    errors.bundle = "先选择一个 Bundle ID";
  }
  if (integerInRange(duration.value, LIMITS.duration[0], LIMITS.duration[1]) == null) {
    errors.duration = "需要是 1 到 10080 的整数分钟";
  }
  if (integerInRange(throttle.value, LIMITS.throttle[0], LIMITS.throttle[1]) == null) {
    errors.throttle = "需要是 1 到 60000 的整数毫秒";
  }
  // 留空表示不用 stub。填了就必须是端口号。
  if (String(dataport.value).trim() !== "" &&
      integerInRange(dataport.value, LIMITS.dataport[0], LIMITS.dataport[1]) == null) {
    errors.dataport = "需要是 0 到 65535 的整数，留空则不用 stub";
  }
  return errors;
}

function showProblems(errors) {
  setFieldError("device", errors.device || "");
  setFieldError("bundle", errors.bundle || "");
  setFieldError("duration", errors.duration || "");
  setFieldError("throttle", errors.throttle || "");
  setFieldError("dataport", errors.dataport || "");
}

function launchToken() {
  const meta = document.querySelector('meta[name="peregrine-token"]');
  if (meta && meta.content) {
    return meta.content;
  }
  try {
    const search = typeof location !== "undefined" && location && location.search ? location.search : "";
    if (search && typeof URLSearchParams !== "undefined") {
      return new URLSearchParams(search).get("token") || "";
    }
  } catch (_) {
    // Minimal test sandboxes may not expose location or URLSearchParams.
  }
  return "";
}

function authOptions(options) {
  const token = launchToken();
  if (!token) {
    return options;
  }
  const base = options ? { ...options } : {};
  base.headers = { ...(base.headers || {}), "X-Peregrine-Token": token };
  return base;
}

function withTokenQuery(href) {
  const token = launchToken();
  if (!token) {
    return href;
  }
  const sep = href.includes("?") ? "&" : "?";
  return href + sep + "token=" + encodeURIComponent(token);
}

async function readJson(url, options) {
  const response = await fetch(url, authOptions(options));
  const body = await response.json().catch(() => ({}));
  if (!response.ok) {
    const error = new Error(body.error || "请求失败");
    error.field = body.field || "";
    error.status = response.status;
    throw error;
  }
  return body;
}

function fillSelect(select, items, placeholder) {
  select.replaceChildren();
  if (items.length === 0) {
    const option = document.createElement("option");
    option.value = "";
    option.textContent = placeholder;
    select.appendChild(option);
    select.disabled = true;
    return;
  }
  select.disabled = false;
  for (const item of items) {
    const option = document.createElement("option");
    option.value = item.value;
    option.textContent = item.label;
    select.appendChild(option);
  }
}

function fillDevices(devices) {
  device.replaceChildren();
  deviceMeta.textContent = devices.length === 0 ? "未连接设备" : "已连接 " + devices.length + " 台设备";
  if (devices.length === 0) {
    fillSelect(device, [], "没有连接的设备");
    setFieldError("device", "没有连接的设备");
    return;
  }
  const known = devices.some((item) => item.udid === savedUdid);
  if (devices.length > 1 && !known) {
    const prompt = document.createElement("option");
    prompt.value = "";
    prompt.textContent = "选择设备";
    device.appendChild(prompt);
  }
    for (const item of devices) {
    const option = document.createElement("option");
    option.value = item.udid;
    option.textContent = item.label;
    option.dataset.kind = item.kind || "device";
    device.appendChild(option);
  }
  device.disabled = false;
  if (known) {
    device.value = savedUdid;
  }
  setFieldError("device", "");
}

function withDeviceQuery(url) {
  const udid = device && device.value ? String(device.value).trim() : "";
  if (!udid) {
    return url;
  }
  const sep = url.includes("?") ? "&" : "?";
  return url + sep + "udid=" + encodeURIComponent(udid);
}

function renderAppsSelect() {
  const q = bundleFilter ? String(bundleFilter.value || "").trim().toLowerCase() : "";
  const prev = bundle.value || savedBundle;
  const filtered = q
    ? allApps.filter((item) => (item.label + " " + item.value).toLowerCase().includes(q))
    : allApps;
  fillSelect(bundle, filtered, allApps.length ? "没有匹配的应用" : "这台设备上没有读到用户应用");
  if (prev && [...bundle.options].some((option) => option.value === prev)) {
    bundle.value = prev;
  }
  showChoice(bundle);
  setFieldError("bundle", bundle.value ? "" : (allApps.length ? "没有匹配的应用" : "这台设备上没有读到用户应用"));
  syncTargetLimits();
}

async function loadApps() {
  const request = ++appsRequest;
  const udid = device.value;
  if (!udid) {
    allApps = [];
    fillSelect(bundle, [], "先选择设备");
    setFieldError("bundle", "");
    return;
  }
  fillSelect(bundle, [], "正在读取应用");
  bundle.disabled = true;
  setFieldError("bundle", "");
  try {
    const data = await readJson("/api/apps?udid=" + encodeURIComponent(udid));
    if (request !== appsRequest) {
      return;
    }
    allApps = (data.apps || []).map((app) => ({ value: app.bundleId, label: app.label }));
    renderAppsSelect();
  } catch (error) {
    if (request !== appsRequest) {
      return;
    }
    allApps = [];
    fillSelect(bundle, [], "应用列表读取失败");
    setFieldError("bundle", error.message);
  }
}

async function loadDevices() {
  const data = await readJson("/api/devices");
  if (!prefsLoaded) {
    duration.value = data.duration || 1;
    throttle.value = data.throttle || 300;
    dataport.value = data.dataport > 0 ? data.dataport : "";
    shots.value = data.shots || "off";
    perf.value = data.perf ? "on" : "off";
    savedBundle = data.bundleId || "";
    savedUdid = data.udid || "";
    prefsLoaded = true;
  }
  fillDevices(data.devices || []);
  await loadApps();
}

function selectedSimulator() {
  const option = device.selectedOptions[0];
  return Boolean(option && option.dataset.kind === "simulator");
}

function syncTargetLimits() {
  const sim = selectedSimulator();
  stubCheck.disabled = start.disabled || !device.value || !bundle.value;
  stubCheck.title = sim
    ? "在模拟器上启动被测应用，直接通过本机 127.0.0.1 探测插桩端口与能力"
    : "在手机上启动被测应用，确认它接入了插桩并在这个端口应答";
  perf.title = sim
    ? "模拟器没有电脑端 Instruments。开启后仅在插桩模式下由 Runner 采集内存、CPU、FPS、主线程卡顿、内存警告"
    : "电脑端每秒采一次被测应用的内存、CPU、线程数、磁盘读写、文件与端口数、唤醒次数和屏幕帧率，并记录前后台切换；插桩模式下另外每步向插桩读一次内存、CPU、FPS、主线程卡顿、内存警告和设备温度。结果和采样报告随设备结果一起导出";
}

function applyStatus(data) {
  const collecting = Boolean(data.collecting);
  const running = Boolean(data.running) || collecting;
  const checking = data.test === "check";
  const diagnostics = data.diagnostics && typeof data.diagnostics === "object" ? data.diagnostics : {};
  const blockerMessage = typeof diagnostics.blocker_message === "string" ? diagnostics.blocker_message.trim() : "";
  const overBudget = Number.isFinite(Number(diagnostics.over_budget_actions)) ? Math.max(0, Number(diagnostics.over_budget_actions)) : 0;
  const terminalState = JSON.stringify([
    data.test, data.exitCode, data.outcome, data.evidence, data.task_end_result, data.end_reason,
    diagnostics.blocker || "", blockerMessage, overBudget
  ]);
  start.disabled = running;
  check.disabled = running || !device.value;
  if (data.backend) {
    document.querySelector(".brand .sub").textContent = "本地启动 · " + (data.backend === "goios" ? "go-ios" : "Xcode");
  }
  stubCheck.disabled = running || !device.value || !bundle.value;
  syncTargetLimits();
  if (data.running && data.stubCheck) {
    setNote(data.stubCheck, /success/.test(data.stubCheck) ? "ok" : "warn");
  }
  stop.disabled = !data.running && !collecting;
  device.disabled = running || device.options.length === 0;
  bundle.disabled = running || !device.value || !bundle.value;
  if (bundleFilter) {
    bundleFilter.disabled = running || !device.value || allApps.length === 0;
  }
  showChoice(device);
  showChoice(bundle);
  refresh.disabled = running || !device.value;
  duration.disabled = running;
  throttle.disabled = running;
  dataport.disabled = running;
  shots.disabled = running;
  perf.disabled = running;
  const hasLog = Boolean(data.hasLog) || Boolean(data.log);
  copyLog.disabled = !hasLog;
  exportLog.disabled = !hasLog;
  exportRun.disabled = !data.hasExport;
  const nextLog = data.log || "";
  if (nextLog !== log.textContent) {
    const nearBottom = log.scrollHeight - log.scrollTop - log.clientHeight < 24;
    setLog(nextLog);
    if (nearBottom) {
      log.scrollTop = log.scrollHeight;
    }
  }
  if (collecting) {
    shownExit = null;
    setStatus(data.simulator || selectedSimulator() ? "正在拉回结果" : "正在收集设备结果和崩溃日志", "running");
  } else if (running) {
    shownExit = null;
    if (!checking && blockerMessage) {
      setStatus("测试进行中（" + blockerMessage + "）", "warn");
    } else if (!checking && overBudget > 0) {
      setStatus("测试进行中（检测到 " + overBudget + " 个动作超预算未返回）", "warn");
    } else {
      setStatus(checking ? "通信检查进行中" : "测试进行中", "running");
    }
  } else if (data.exitCode != null && terminalState !== shownExit) {
    shownExit = terminalState;
    if (checking) {
      setStatus(data.exitCode === 0 ? "通信检查通过" : "通信检查未通过，退出码 " + data.exitCode, data.exitCode === 0 ? "done" : "error");
    } else if (data.outcome === "blocked") {
      const reason = data.end_reason || data.task_end_result;
      const message = {
        paywall_exit_exhausted: "付费墙退出预算耗尽，探索阻塞，提前终止",
        paywall_exit_unverified: "付费墙退出未确认，探索阻塞，提前终止",
        image_preview_exhausted: "大图退出预算耗尽，探索阻塞，提前终止"
      }[reason] || "探索阻塞，提前终止";
      setStatus(message + (data.evidence === "incomplete" ? "；结果采集不完整" : ""), "warn");
    } else if (data.evidence === "incomplete") {
      setStatus("这一轮结果采集不完整，退出码 " + data.exitCode, "warn");
    } else if (data.exitCode === 0) {
      if (overBudget > 0) {
        setStatus("这一轮已结束（期间有 " + overBudget + " 个动作超预算未返回）", "warn");
      } else {
        setStatus("这一轮已结束", "done");
      }
    } else if (blockerMessage) {
      setStatus("这一轮已停止，退出码 " + data.exitCode + "：" + blockerMessage, "error");
    } else if (overBudget > 0) {
      setStatus("这一轮已停止，退出码 " + data.exitCode + "（有 " + overBudget + " 个动作超预算未返回）", "error");
    } else {
      setStatus("这一轮已停止，退出码 " + data.exitCode, "error");
    }
  } else if (!running && statusKind === "running") {
    setStatus("等待开始", "idle");
  }
  const stubDiag = diagnostics.stub_diagnostics && typeof diagnostics.stub_diagnostics === "object" ? diagnostics.stub_diagnostics : null;
  const stubDiagKey = !running && stubDiag && stubDiag.observations > 0
    ? [data.stamp || "", stubDiag.observations, stubDiag.truncated || 0, stubDiag.hit_test_rate].join(":")
    : "";
  if (stubDiagKey && stubDiagKey !== applyStatus.lastStubDiagKey) {
    applyStatus.lastStubDiagKey = stubDiagKey;
    const rate = typeof stubDiag.hit_test_rate === "number" ? Math.round(stubDiag.hit_test_rate * 100) + "%" : "无";
    const truncated = Number(stubDiag.truncated || 0);
    setNote("插桩诊断：采样 " + stubDiag.observations + " 帧，截断 " + truncated + " 次，hit_test 有效率 " + rate, truncated > 0 ? "warn" : "ok");
  }
}

async function refreshStatus() {
  const request = ++statusRequest;
  const data = await readJson(withDeviceQuery("/api/status"));
  if (request !== statusRequest) {
    return data;
  }
  applyStatus(data);
  return data;
}

// The closed select cuts long labels; the tooltip shows the whole choice.
function showChoice(select) {
  const chosen = select.selectedOptions[0];
  select.title = chosen ? chosen.textContent : "";
}

function showField(id) {
  const current = problems();
  setFieldError(id, current[id] || "");
}

device.addEventListener("change", () => {
  showChoice(device);
  savedBundle = "";
  setNote(selectedSimulator() ? "模拟器支持本机 127.0.0.1 探测插桩；电脑端不采帧率、不拉崩溃日志" : "");
  setFieldError("device", device.value ? "" : "先选择一台设备");
  syncTargetLimits();
  loadApps().then(refreshStatus).catch((error) => setStatus(error.message, "error"));
});

refresh.addEventListener("click", () => {
  loadApps().then(refreshStatus).catch((error) => setFieldError("bundle", error.message));
});

duration.addEventListener("input", () => showField("duration"));
duration.addEventListener("change", () => showField("duration"));
throttle.addEventListener("input", () => showField("throttle"));
throttle.addEventListener("change", () => showField("throttle"));
dataport.addEventListener("input", () => {
  showField("dataport");
  setNote("");
});
dataport.addEventListener("change", () => showField("dataport"));
if (bundleFilter) {
  bundleFilter.addEventListener("input", renderAppsSelect);
}

bundle.addEventListener("change", () => {
  savedBundle = bundle.value;
  showChoice(bundle);
  setNote("");
  stubCheck.disabled = !device.value || !bundle.value || start.disabled;
});

stubCheck.addEventListener("click", async () => {
  const all = problems();
  const port = integerInRange(dataport.value, LIMITS.dataport[0], LIMITS.dataport[1]) || 0;
  const errors = {};
  for (const key of ["device", "bundle"]) {
    if (all[key]) {
      errors[key] = all[key];
    }
  }
  if (all.dataport) {
    errors.dataport = all.dataport;
  } else if (port === 0) {
    errors.dataport = "先填写数据端口";
  }
  showProblems(errors);
  if (Object.keys(errors).length > 0) {
    return;
  }
  stubCheck.disabled = true;
  setNote("正在手机上重启被测应用并探测端口，约需 10 秒");
  try {
    const query = new URLSearchParams({ udid: device.value, bundleId: bundle.value, dataport: String(port) });
    const data = await readJson("/api/stub?" + query.toString());
    setNote(data.message, data.state === "ok" ? "ok" : "warn");
  } catch (error) {
    if (error.field) {
      setFieldError(error.field, error.message);
    }
    setNote(error.message, "warn");
  } finally {
    stubCheck.disabled = !device.value || !bundle.value || start.disabled;
  }
});

document.querySelector("#launch-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const errors = problems();
  showProblems(errors);
  if (Object.keys(errors).length > 0) {
    setStatus("先改掉标红的输入", "warn");
    return;
  }
  start.disabled = true;
  const port = integerInRange(dataport.value, LIMITS.dataport[0], LIMITS.dataport[1]) || 0;
  setStatus(port > 0 ? "正在检测插桩并启动" : "正在启动", "running");
  try {
    const data = await readJson("/api/start", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        udid: device.value,
        bundleId: bundle.value,
        duration: integerInRange(duration.value, LIMITS.duration[0], LIMITS.duration[1]),
        throttle: integerInRange(throttle.value, LIMITS.throttle[0], LIMITS.throttle[1]),
        dataport: integerInRange(dataport.value, LIMITS.dataport[0], LIMITS.dataport[1]) || 0,
        shots: shots.value,
        perf: perf.value === "on"
      })
    });
    showProblems({});
    statusRequest += 1;
    applyStatus(data);
  } catch (error) {
    if (error.field) {
      setFieldError(error.field, error.message);
    }
    setStatus(error.message, "error");
    start.disabled = false;
  }
});

check.addEventListener("click", async () => {
  const all = problems();
  const port = integerInRange(dataport.value, LIMITS.dataport[0], LIMITS.dataport[1]) || 0;
  const errors = {};
  for (const key of ["device", "dataport"]) {
    if (all[key]) {
      errors[key] = all[key];
    }
  }
  if (port > 0 && all.bundle) {
    errors.bundle = "检查插桩时需要选择被测应用";
  }
  showProblems(errors);
  if (Object.keys(errors).length > 0) {
    setStatus("先改掉标红的输入", "warn");
    return;
  }
  check.disabled = true;
  start.disabled = true;
  setStatus("正在启动通信检查", "running");
  try {
    const data = await readJson("/api/start", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        test: "check",
        udid: device.value,
        bundleId: port > 0 ? bundle.value : "",
        dataport: port
      })
    });
    statusRequest += 1;
    applyStatus(data);
  } catch (error) {
    if (error.field) {
      setFieldError(error.field, error.message);
    }
    setStatus(error.message, "error");
    check.disabled = false;
    start.disabled = false;
  }
});

async function fetchLogText() {
  const response = await fetch(withDeviceQuery("/api/log"), authOptions());
  if (!response.ok) {
    throw new Error("日志读取失败");
  }
  return response.text();
}

copyLog.addEventListener("click", async () => {
  try {
    const text = await fetchLogText();
    if (!text) {
      copyLog.textContent = "空";
    } else {
      if (navigator.clipboard && navigator.clipboard.writeText) {
        await navigator.clipboard.writeText(text);
      } else {
        const ta = document.createElement("textarea");
        ta.value = text;
        ta.style.position = "fixed";
        ta.style.opacity = "0";
        document.body.appendChild(ta);
        ta.select();
        document.execCommand("copy");
        ta.remove();
      }
      copyLog.textContent = "已复制";
    }
  } catch (error) {
    copyLog.textContent = "失败";
    setStatus(error.message, "error");
  } finally {
    setTimeout(() => {
      copyLog.textContent = "复制";
    }, 1600);
  }
});

function download(href) {
  const link = document.createElement("a");
  link.href = withTokenQuery(withDeviceQuery(href));
  document.body.appendChild(link);
  link.click();
  link.remove();
}

exportLog.addEventListener("click", () => download("/api/log?download=1"));

exportRun.addEventListener("click", () => download("/api/export"));

stop.addEventListener("click", async () => {
  stop.disabled = true;
  setStatus("正在终止", "warn");
  try {
    const data = await readJson(withDeviceQuery("/api/stop"), { method: "POST" });
    statusRequest += 1;
    applyStatus(data);
  } catch (error) {
    setStatus(error.message, "error");
    stop.disabled = false;
  }
});

async function pollStatusLoop() {
  while (true) {
    const started = Date.now();
    const hidden = typeof document !== "undefined" && Boolean(document.hidden);
    if (!hidden) {
      try {
        await refreshStatus();
      } catch (error) {
        setStatus(error.message, "error");
      }
    }
    const interval = statusKind === "running" ? STATUS_POLL_ACTIVE_MS : STATUS_POLL_IDLE_MS;
    const delay = Math.max(0, interval - (Date.now() - started));
    await new Promise((resolve) => setTimeout(resolve, delay));
  }
}

if (typeof document !== "undefined" && typeof document.addEventListener === "function") {
  document.addEventListener("visibilitychange", () => {
    if (!document.hidden) {
      refreshStatus().catch(() => {});
    }
  });
}

loadDevices()
  .then(refreshStatus)
  .then(() => {
    pollStatusLoop();
  })
  .catch((error) => {
    setFieldError("device", error.message);
    setStatus(error.message, "error");
  });

if (typeof window !== "undefined") {
  window.PeregrineUI = { readJson, withTokenQuery, setStatus };
}
