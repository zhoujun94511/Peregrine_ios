// History reports, defect ledger, trends, visual diff, login-resume, and suite runner panels.
// Loaded as a classic script right after /launch.js (zero-build, works directly from server.py).
(function () {
  const ui = typeof window !== "undefined" ? window.PeregrineUI : null;
  if (!ui) return;
  const { readJson, withTokenQuery } = ui;

  const toggleRuns = document.querySelector("#toggle-runs");
  const closeRunsBtn = document.querySelector("#close-runs");
  const runsPane = document.querySelector("#runs-pane");
  const refreshRunsBtn = document.querySelector("#refresh-runs");
  const openReproBtn = document.querySelector("#open-repro");
  const openDiffBtn = document.querySelector("#open-diff");
  const runsList = document.querySelector("#runs-list");
  const runDetail = document.querySelector("#run-detail");
  const runsSearch = document.querySelector("#runs-search");
  const verdictBtns = Array.from(document.querySelectorAll(".verdict-filter"));
  const suiteDialog = document.querySelector("#suite-dialog");
  const suiteSelect = document.querySelector("#suite-select");
  const diffDialog = document.querySelector("#diff-dialog");
  const diffSelect = document.querySelector("#diff-select");
  const diffDesc = document.querySelector("#diff-dialog-desc");

  let selectedRunId = "";
  let selectedBundleId = "";
  let cachedRuns = [];
  let activeVerdict = "ALL";
  let detailRequest = 0;

  function clearSelection() {
    selectedRunId = "";
    selectedBundleId = "";
    if (openReproBtn) openReproBtn.disabled = true;
    if (openDiffBtn) openDiffBtn.disabled = true;
    if (runsList) {
      runsList.querySelectorAll("li.active").forEach((n) => n.classList.remove("active"));
    }
  }

  function renderRunsList() {
    if (!runsList) return;
    const q = (runsSearch ? runsSearch.value : "").trim().toLowerCase();
    const filtered = cachedRuns.filter((row) => {
      const verdict = (row.verdict || "PASS").toUpperCase();
      if (activeVerdict !== "ALL" && verdict !== activeVerdict) return false;
      if (!q) return true;
      const hay = `${row.app_name || ""} ${row.bundle_id || ""} ${row.run_id || ""}`.toLowerCase();
      return hay.includes(q);
    });
    runsList.innerHTML = "";
    if (!filtered.length) {
      const li = document.createElement("li");
      li.className = "runs-empty";
      li.textContent = cachedRuns.length ? "没有匹配的轮次" : "暂无已完成轮次";
      runsList.appendChild(li);
      return;
    }
    filtered.forEach((row) => {
      const li = document.createElement("li");
      li.tabIndex = 0;
      if (row.run_id === selectedRunId) li.classList.add("active");
      const info = document.createElement("div");
      info.className = "run-item-info";
      const title = document.createElement("span");
      title.className = "run-item-app";
      title.textContent = row.app_name || (row.bundle_id ? row.bundle_id.split(".").pop() : row.run_id);
      const meta = document.createElement("span");
      meta.className = "run-item-meta";
      const stamp = (row.run_id || "").replace(/^run-/, "");
      const med = row.median_ms != null ? `${row.median_ms}ms` : "-";
      const peak = row.peak_mb != null ? `${row.peak_mb}MiB` : "-";
      meta.textContent = `${stamp} · ${med} · ${peak}`;
      info.appendChild(title);
      info.appendChild(meta);

      const badge = document.createElement("span");
      badge.className = "badge " + (row.verdict || "PASS");
      badge.textContent = row.verdict || "PASS";
      li.appendChild(info);
      li.appendChild(badge);
      const activate = () => {
        runsList.querySelectorAll("li.active").forEach((n) => n.classList.remove("active"));
        li.classList.add("active");
        loadRunDetail(row.run_id, row.bundle_id || "");
      };
      li.addEventListener("click", activate);
      li.addEventListener("keydown", (e) => {
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          activate();
        }
      });
      runsList.appendChild(li);
    });
  }

  async function loadRunsList() {
    if (!runsList || !runDetail) return;
    runsList.textContent = "加载中...";
    try {
      const data = await readJson("/api/runs?limit=50");
      cachedRuns = Array.isArray(data.runs) ? data.runs : [];
      renderRunsList();
    } catch (err) {
      runsList.textContent = "读取失败: " + err.message;
    }
  }

  async function loadRunDetail(runId, bundleId) {
    if (!runDetail) return;
    const req = ++detailRequest;
    selectedRunId = runId || "";
    selectedBundleId = bundleId || "";
    if (openReproBtn) openReproBtn.disabled = !selectedRunId;
    if (openDiffBtn) openDiffBtn.disabled = !selectedRunId;
    runDetail.textContent = "加载报告中...";
    try {
      const [data, memDiag] = await Promise.all([
        readJson("/api/runs/" + encodeURIComponent(runId) + "/report"),
        readJson("/api/runs/" + encodeURIComponent(runId) + "/memory").catch(() => null),
      ]);
      if (req !== detailRequest) return;
      const s = data.summary || {};
      if (s.bundle_id) selectedBundleId = s.bundle_id;
      const appTitle = s.app_name && s.app_name !== s.bundle_id ? `${s.app_name} (${s.bundle_id || "-"})` : (s.bundle_id || "-");
      const lines = [
        `轮次: ${s.run_id || runId}   应用: ${appTitle}   结论: ${s.verdict || "-"}`,
        `动作: ${s.actions ?? 0}   换屏率: ${s.change_rate ?? 0}   重启/启动: ${s.launches ?? 0}   门外: ${s.outside_steps ?? 0}`,
        `视觉推理(去首帧): 中位 ${s.median_ms ?? "-"} ms / 最大 ${s.max_ms ?? "-"} ms (${s.visual_frames ?? 0} 帧, 缓存 ${s.visual_cache_hits ?? 0})`,
        `内存峰值: ${s.peak_mb != null ? s.peak_mb + " MiB" : "-"}   内存曲线: ${s.memory_curve_kind || "-"}   持续掉帧: ${s.sustained_hitches ?? 0} 次`,
        `崩溃: ${s.crashes ?? 0}   视觉异常: ${s.visual_defects ?? 0}   购买误点: ${s.purchase_clicks ?? 0}`,
      ];
      if (memDiag && Array.isArray(memDiag.segments) && memDiag.segments.length) {
        const segText = memDiag.segments.slice(0, 4).map((seg) =>
          `PID ${seg.pid}: ${seg.kind} (峰值 ${seg.peak_mb} MiB, 斜率 ${seg.slope_mb_per_min} MiB/m, 底线 ${seg.floor_rise_mb >= 0 ? "+" : ""}${seg.floor_rise_mb} MiB)`
        ).join(" | ");
        lines.push("内存曲线诊断: " + segText);
      }
      if (Array.isArray(s.reasons) && s.reasons.length) {
        lines.push("门禁原因: " + s.reasons.join("; "));
      }
      if (s.class_counts) {
        const nonZero = Object.entries(s.class_counts).filter(([, v]) => v > 0).map(([k, v]) => `${k}=${v}`);
        if (nonZero.length) lines.push("关键类别出框: " + nonZero.join(", "));
      }
      if (data.perf_report) {
        lines.push("\n--- perf-report.txt ---\n" + data.perf_report.trim());
      }
      if (data.crash_report) {
        lines.push("\n--- crash-report.md ---\n" + data.crash_report.trim());
      }
      runDetail.textContent = lines.join("\n");
    } catch (err) {
      if (req !== detailRequest) return;
      runDetail.textContent = "报告加载失败: " + err.message;
    }
  }

  document.querySelectorAll("[data-close-dialog]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const dlg = document.getElementById(btn.getAttribute("data-close-dialog"));
      if (dlg && typeof dlg.close === "function") dlg.close();
    });
  });

  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape" && runsPane && !runsPane.hidden && !document.querySelector("dialog[open]")) {
      runsPane.hidden = true;
    }
  });

  if (runsSearch) {
    runsSearch.addEventListener("input", renderRunsList);
  }
  verdictBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      activeVerdict = btn.dataset.verdict || "ALL";
      verdictBtns.forEach((b) => b.classList.toggle("active", b === btn));
      renderRunsList();
    });
  });

  if (toggleRuns && runsPane) {
    toggleRuns.addEventListener("click", () => {
      const opening = runsPane.hidden;
      runsPane.hidden = !opening;
      if (opening) loadRunsList();
    });
  }

  if (closeRunsBtn && runsPane) {
    closeRunsBtn.addEventListener("click", () => {
      runsPane.hidden = true;
    });
  }

  if (refreshRunsBtn) {
    refreshRunsBtn.addEventListener("click", loadRunsList);
  }

  const openTrendsBtn = document.querySelector("#open-trends");
  if (openTrendsBtn) {
    openTrendsBtn.addEventListener("click", () => {
      window.open(withTokenQuery("/api/trends/html"), "_blank", "noopener");
    });
  }

  const showDefectsBtn = document.querySelector("#show-defects");
  if (showDefectsBtn && runsPane && runDetail) {
    showDefectsBtn.addEventListener("click", async () => {
      detailRequest += 1;
      clearSelection();
      runsPane.hidden = false;
      runDetail.textContent = "加载缺陷台账与套件模板中...";
      try {
        const [defData, suiteData, trendData] = await Promise.all([
          readJson("/api/defects"),
          readJson("/api/suites"),
          readJson("/api/trends").catch(() => ({ version_comparisons: [] })),
        ]);
        const lines = ["=== 内置回归套件模板 ==="];
        (suiteData.suites || []).forEach((s) => {
          lines.push(`- ${s.name} (${s.app_count} 款): python3 tools/launch/cli.py suite --config tools/launch/suites/${s.file} --all-devices --retries 1`);
        });
        const comps = trendData.version_comparisons || [];
        if (comps.length) {
          lines.push(`\n=== 跨版本横评（上版本 → 当前版本，共 ${comps.length} 款）===`);
          comps.slice(0, 15).forEach((c) => {
            const appLabel = c.app_name && c.app_name !== c.bundle_id ? `${c.app_name} (${c.bundle_id})` : c.bundle_id;
            const pm = c.prev || {};
            const cm = c.curr || {};
            const dm = c.delta || {};
            const memTxt = pm.peak_mb != null && cm.peak_mb != null
              ? `内存 ${pm.peak_mb}→${cm.peak_mb} MiB (${dm.peak_mb >= 0 ? "+" : ""}${dm.peak_mb})`
              : "内存 -";
            const chgTxt = pm.change_rate != null && cm.change_rate != null
              ? `换屏 ${pm.change_rate}→${cm.change_rate}`
              : "换屏 -";
            lines.push(`- ${appLabel} v${c.prev_version}→v${c.curr_version} [${cm.latest_verdict || "PASS"}] · ${memTxt} · ${chgTxt} · 崩溃 ${pm.crashes || 0}→${cm.crashes || 0}`);
          });
        }
        const items = defData.items || [];
        const statusCounts = { open: 0, resolved: 0, fixed: 0, ignored: 0 };
        items.forEach((d) => {
          const st = d.status || "open";
          statusCounts[st] = (statusCounts[st] || 0) + 1;
        });
        lines.push(`\n=== 跨轮缺陷指纹台账（共 ${defData.total || 0} 条：open ${statusCounts.open} / resolved ${statusCounts.resolved} / fixed ${statusCounts.fixed} / ignored ${statusCounts.ignored}）===`);
        if (!items.length) {
          lines.push("暂无记录（运行套件后自动累计）");
        } else {
          items.slice(0, 30).forEach((d) => {
            const st = d.status || "open";
            const tag = d.seen_count <= 1 ? "[NEW]" : `[x${d.seen_count}]`;
            const appLabel = d.app_name && d.app_name !== d.bundle_id ? `${d.app_name} (${d.bundle_id})` : d.bundle_id;
            const extra = st === "resolved" && d.resolved_at ? `, resolved: ${d.resolved_at}` : "";
            lines.push(`[${st}] ${tag} ${d.signature} · ${appLabel} · ${d.kind} · ${d.title} (last: ${d.last_seen}${extra})`);
          });
          lines.push("\n状态管理命令: python3 tools/launch/cli.py ledger --set-status <SIGNATURE> fixed|resolved|ignored|open");
        }
        runDetail.textContent = lines.join("\n");
      } catch (err) {
        runDetail.textContent = "读取失败: " + err.message;
      }
    });
  }

  if (openReproBtn) {
    openReproBtn.addEventListener("click", () => {
      if (!selectedRunId) return;
      window.open(withTokenQuery("/api/runs/" + encodeURIComponent(selectedRunId) + "/repro"), "_blank", "noopener");
    });
  }

  if (openDiffBtn && diffDialog && diffSelect) {
    openDiffBtn.addEventListener("click", () => {
      if (!selectedRunId) return;
      const candidates = cachedRuns.filter((r) => r.run_id !== selectedRunId);
      const sameApp = selectedBundleId ? candidates.filter((r) => r.bundle_id === selectedBundleId) : [];
      const ordered = sameApp.concat(candidates.filter((r) => !sameApp.includes(r)));
      diffSelect.replaceChildren();
      if (!ordered.length) {
        runDetail.textContent = "暂无可对比的历史基线轮次";
        return;
      }
      ordered.forEach((r) => {
        const opt = document.createElement("option");
        opt.value = r.run_id;
        const app = r.app_name || r.bundle_id || "";
        const tag = selectedBundleId && r.bundle_id === selectedBundleId ? "[同应用] " : "";
        opt.textContent = `${tag}${r.run_id} · ${app} · ${r.verdict || "PASS"}`;
        diffSelect.appendChild(opt);
      });
      if (diffDesc) {
        diffDesc.textContent = `当前轮次：${selectedRunId}（优先展示同应用历史基线）`;
      }
      diffDialog.showModal();
    });
    diffDialog.addEventListener("submit", () => {
      const baseId = diffSelect.value;
      if (!baseId || !selectedRunId) return;
      const url = withTokenQuery("/api/visual-diff?before=" + encodeURIComponent(baseId) + "&after=" + encodeURIComponent(selectedRunId));
      window.open(url, "_blank", "noopener");
    });
  }

  const resumeLoginBtn = document.querySelector("#resume-login");
  if (resumeLoginBtn) {
    resumeLoginBtn.addEventListener("click", async () => {
      resumeLoginBtn.disabled = true;
      try {
        const resp = await fetch(withTokenQuery("/api/login-resume"), {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: "{}",
        });
        const res = await resp.json();
        resumeLoginBtn.textContent = res.ok ? "已发送放行" : "未检测到等待";
      } catch (_err) {
        resumeLoginBtn.textContent = "放行失败";
      } finally {
        setTimeout(() => {
          resumeLoginBtn.textContent = "已登录放行";
          resumeLoginBtn.disabled = false;
        }, 1800);
      }
    });
  }

  const runSuiteBtn = document.querySelector("#run-suite-btn");
  if (runSuiteBtn && runsPane && runDetail) {
    let suitePollTimer = null;
    const pollSuiteStatus = async () => {
      try {
        const st = await readJson("/api/suite/status");
        const header = st.running
          ? `=== 套件运行中：${st.suite_file} ===`
          : `=== 套件已结束：${st.suite_file || "-"} (exit=${st.exit_code ?? "-"}) ===`;
        runDetail.textContent = header + "\n" + (st.log_tail || []).join("\n");
        runSuiteBtn.textContent = st.running ? "停止套件" : "跑套件";
        if (!st.running && suitePollTimer) {
          clearInterval(suitePollTimer);
          suitePollTimer = null;
        }
      } catch (_e) {}
    };
    const startSuiteFile = async (suiteFile) => {
      if (!suiteFile) return;
      try {
        const resp = await fetch(withTokenQuery("/api/suite/start"), {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ suite_file: suiteFile, all_devices: true, retries: 1 }),
        });
        const res = await resp.json();
        if (!resp.ok) {
          runDetail.textContent = "启动套件失败: " + (res.error || resp.status);
          return;
        }
        await pollSuiteStatus();
        if (!suitePollTimer) suitePollTimer = setInterval(pollSuiteStatus, 3000);
      } catch (err) {
        runDetail.textContent = "操作失败: " + err.message;
      }
    };
    if (suiteDialog && suiteSelect) {
      suiteDialog.addEventListener("submit", () => {
        if (suiteSelect.value) startSuiteFile(suiteSelect.value);
      });
    }
    runSuiteBtn.addEventListener("click", async () => {
      runsPane.hidden = false;
      try {
        const st = await readJson("/api/suite/status");
        if (st.running) {
          await fetch(withTokenQuery("/api/suite/stop"), { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" });
          await pollSuiteStatus();
          return;
        }
        const suiteData = await readJson("/api/suites");
        const suites = suiteData.suites || [];
        if (!suites.length) {
          runDetail.textContent = "未找到内置套件模板";
          return;
        }
        if (suiteDialog && suiteSelect) {
          suiteSelect.replaceChildren();
          suites.forEach((s) => {
            const opt = document.createElement("option");
            opt.value = s.file;
            opt.textContent = `${s.name} (${s.app_count} 款) · ${s.file}`;
            suiteSelect.appendChild(opt);
          });
          suiteDialog.showModal();
        } else {
          startSuiteFile(suites[0].file);
        }
      } catch (err) {
        runDetail.textContent = "操作失败: " + err.message;
      }
    });
  }
})();
