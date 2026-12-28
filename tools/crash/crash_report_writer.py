"""Crash/jetsam markdown & JSON report formatting helpers extracted from tools/crash/collect.py."""

from datetime import datetime, timezone
import importlib.util
import json
import os
import pathlib
import re
import shutil
import sys

_source_report = sys.modules.get("peregrine_source_report")
if _source_report is None:
    _source_spec = importlib.util.spec_from_file_location(
        "peregrine_source_report", pathlib.Path(__file__).with_name("source_report.py"))
    _source_report = importlib.util.module_from_spec(_source_spec)
    sys.modules["peregrine_source_report"] = _source_report
    _source_spec.loader.exec_module(_source_report)

CRASH_KINDS = ("suspected_crash", "suspected_crash_restart")


def parse_time(value):
    value = (value or "").strip()
    if re.fullmatch(r"\d+(\.\d+)?", value):
        return datetime.fromtimestamp(float(value), timezone.utc)
    for pattern in ("%Y-%m-%d %H:%M:%S.%f %z", "%Y-%m-%d %H:%M:%S %z", "%Y-%m-%dT%H:%M:%SZ"):
        try:
            parsed = datetime.strptime(value, pattern)
        except ValueError:
            continue
        else:
            return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)
    for pattern in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%dT%H:%M:%S"):
        try:
            return datetime.strptime(value, pattern).astimezone()
        except ValueError:
            continue
    try:
        iso_val = value[:-1] + "+00:00" if value.endswith("Z") else value
        parsed = datetime.fromisoformat(iso_val)
        return parsed if parsed.tzinfo else parsed.astimezone()
    except ValueError:
        pass
    raise ValueError("unknown time %r" % value)


def local_text(moment):
    return moment.astimezone().strftime("%Y-%m-%d %H:%M:%S")


_local_text = local_text
_parse_time = parse_time


def steps_rows(steps):
    rows = ["| 时间 | 页面 | 动作 | 目标 |", "| --- | --- | --- | --- |"]
    for step in steps:
        try:
            moment = _local_text(_parse_time(step.get("time")))
        except ValueError:
            moment = str(step.get("time") or "")
        def _cell(val):
            return str(val or "").replace("\r", " ").replace("\n", " ").replace("|", "\\|")
        rows.append("| %s | %s | %s | %s |" % (_cell(moment), _cell(step.get("activity")), _cell(step.get("act")), _cell(step.get("target"))))
    return rows


def table_rows(pairs):
    rows = ["| 项目 | 内容 |", "| --- | --- |"]
    for label, value in pairs:
        text = value if isinstance(value, str) else ""
        if text:
            rows.append("| %s | %s |" % (label, text.replace("|", "\\|")))
    return rows


def diagnostic_text(value):
    if isinstance(value, str):
        return " ".join(value.splitlines()) or "未记录"
    if type(value) in (int, float) and -float("inf") < value < float("inf"):
        return str(value)
    return "未记录"


def milliseconds_text(value):
    # JSON booleans, negative values, and non-finite values are not durations.
    if type(value) in (int, float) and 0 <= value < float("inf"):
        return "%s ms" % value
    return "未记录"


def timeout_rows(item):
    action = item.get("action")
    action = action if isinstance(action, dict) else {}
    timing = item.get("timing")
    timing = timing if isinstance(timing, dict) else {}
    pairs = [
        ("动作", diagnostic_text(action.get("type"))),
        ("目标", diagnostic_text(action.get("target"))),
        ("结果（日志记录）", diagnostic_text(item.get("result"))),
        ("App 状态（日志记录）", diagnostic_text(item.get("app_state"))),
        ("超预算阈值", milliseconds_text(item.get("timeout_ms"))),
        ("实际动作耗时", milliseconds_text(action.get("duration_ms"))),
        ("最慢观测阶段", diagnostic_text(timing.get("slowest_phase"))),
    ]
    if "failure_phase" in timing:
        pairs.append(("失败观测阶段（日志记录）", diagnostic_text(timing["failure_phase"])))
    if "diagnostic_overhead_ms" in timing:
        pairs.append(("诊断记录开销（不计入动作预算）", milliseconds_text(timing["diagnostic_overhead_ms"])))
    rows = table_rows(pairs)
    phases = timing.get("phases_ms")
    if isinstance(phases, dict) and phases:
        rows += ["", "| 观测阶段 | 耗时 |", "| --- | --- |"]
        for phase, duration in phases.items():
            rows.append("| %s | %s |" % (diagnostic_text(phase).replace("|", "\\|"), milliseconds_text(duration)))
    else:
        rows += ["", "各观测阶段耗时：未记录。"]
    return rows


def version_text(app):
    version = app.get("version") or ""
    build = app.get("build") or ""
    if version and build:
        return "%s (%s)" % (version, build)
    return version or build


def form_recovery_rows(summary):
    if not isinstance(summary, dict):
        return []
    metrics = (
        ("form_episodes", "表单恢复轮次"),
        ("form_fill_attempts", "填写尝试"),
        ("form_close_attempts", "关闭尝试"),
        ("form_back_attempts", "返回尝试"),
        ("form_dismiss_attempts", "收起尝试"),
        ("form_restart_attempts", "重启尝试"),
        ("form_action_failures", "动作执行失败"),
        ("form_confirmed_exits", "确认退出（恢复成功）"),
        ("form_unconfirmed_exits", "未确认退出（不计恢复成功）"),
        ("form_exhausted", "恢复耗尽（未解决）"),
    )
    rows = []
    for key, label in metrics:
        if key not in summary:
            continue
        value = summary[key]
        count = str(value) if type(value) is int and value >= 0 else "未记录"
        rows.append("| %s | %s |" % (label, count))
    if not rows:
        return []
    return [
        "## 表单恢复计量",
        "",
        "动作执行成功不等于恢复成功；退出由后续页面观察确认；耗尽属于未解决。未确认退出不计恢复成功。",
        "",
        "| 指标 | 次数 |",
        "| --- | --- |",
        *rows,
        "",
    ]


def exploration_feedback_rows(summary):
    if not isinstance(summary, dict):
        return []
    metrics = (
        ("back_gesture_prepared", "返回手势准备", "当前窗口生成的拖动请求；不代表已注入或离页"),
        ("back_gesture_commands_returned", "返回手势调用完成", "XCTest 拖动调用已返回；不代表返回成功，离页由后验确认"),
        ("back_gesture_invalid_windows", "返回窗口无效未注入", "窗口不可用于构造手势；不计实际输入或 App 缺陷"),
        ("back_gesture_window_changes", "返回窗口变化未注入", "坐标准备或诊断期间窗口发生变化，放弃本次旧几何输入"),
        ("planning_back_preparation_refusals", "前沿耗尽返回准备被拒绝", "独立当前回执确认未注入；有限换向的请求预算，不增加真实尝试或离页计量"),
        ("visual_input_attempts", "视觉后验未知的普通输入尝试", "真实前台回执确认已尝试；不代表送达成功、页面覆盖或业务成功"),
        ("visual_repeated_input_attempts", "视觉近期区域重复输入尝试", "近期粗网格或手势重复；可能来自不同页面，不据此认定卡死"),
        ("visual_diversion_requests", "视觉探索方向切换请求", "重复输入后轮换上滑、下滑、返回的请求；不等于已执行或恢复成功"),
        ("visual_diversion_attempts", "视觉方向切换注入尝试", "执行回执确认已尝试换方向；恢复结果由后验单独记录"),
        ("visual_diversion_not_injected", "视觉方向切换未注入", "请求被执行边界拒绝或未尝试；不计输入动作或 App 缺陷"),
        ("exploration_novel_targets", "新增成功尝试目标", "首次成功送达此前未尝试目标；不是业务成功或精确点击率"),
        ("exploration_novel_pages", "新增确认页面族", "后验稳定导航到此前未见页面族；不等同业务页面总覆盖率"),
        ("exploration_novel_edges", "新增确认路径", "后验确认此前未见路径；重复旧路径不补充探索预算"),
        ("exploration_cycle_escapes", "遍历停滞方向切换请求", "无可达前沿且连续真实尝试没有新增探索时的有限脱困请求；非成功恢复"),
        ("planning_ineffective_fallback_backs", "前沿耗尽返回未离页观察", "当前没有可执行前沿时返回，后续语义观察仍为原页；触发有限换向的证据，非 App 卡死或恢复成功"),
        ("exploration_cycle_exhausted", "遍历脱困预算耗尽", "无可达前沿且重启禁用或安全拒绝，有限恢复请求耗尽后结束；不代表覆盖了整个应用"),
        ("exploration_cycle_restart_cooldowns", "遍历重启冷却", "真实发起重启后的尝试冷却，不视为新增探索"),
        ("exploration_max_stagnant_attempts", "最长连续无新增探索尝试数", "真实回执推进，等待和零注入不增加；页面间往返不清零"),
        ("planning_deferred_frontier_choices", "仍保留暂缓前沿的决策次数", "当步有待探索目标暂不可执行；保留发现记录，不授权执行，不等于新增覆盖"),
        ("planning_max_deferred_frontier_actions", "单次最多暂缓前沿目标", "当前发现但暂不可执行的未试目标上限；不是累计独立目标数"),
        ("image_preview_exhaustions", "大图专用退出耗尽终止", "专用恢复预算耗尽后提前结束本轮；未跑满时长，不是退出成功或应用缺陷"),
        ("paywall_exit_exhaustions", "付费墙退出受阻终止", "退出请求耗尽后，新鲜观察仍确认付费墙；未跑满时长，不代表恢复成功或应用卡死"),
        ("paywall_exit_unverified_ends", "付费墙退出未确认终止", "退出请求耗尽后，有限观察仍无法确认页面状态；不是恢复成功、覆盖完成或应用缺陷"),
        ("planning_frontier_choices", "共同规划：未尝试分支选择", "同一页面族内优先尚未实际注入的动作；选择不等于执行或覆盖"),
        ("planning_route_choices", "共同规划：已确认路径返回", "当前分支已耗尽，沿已实际执行并确认的转移返回其他未尝试分支"),
        ("planning_exhausted_choices", "共同规划：可达分支耗尽", "当前没有可选未尝试动作或可用返回路径，交给既有有限恢复"),
        ("planning_executed", "共同规划：执行后待观察", "成功返回且有注入尝试的普通动作；不代表业务成功"),
        ("planning_not_injected", "共同规划：未注入", "执行前拒绝，未消耗已尝试分支预算，未建立转移"),
        ("planning_execution_failed", "共同规划：注入尝试失败", "有注入尝试但未成功返回；保留尝试事实，不建立确认转移"),
        ("planning_navigation", "共同规划：确认结构转移", "执行后连续两次稳定观察确认不同页面结构；非业务成功或因果证明"),
        ("planning_value_changes", "共同规划：业务值变化", "同页面族中已知输入或控件值变化；与结构转移分开计量"),
        ("planning_content_changes", "共同规划：内容变化", "同页面族文本或内容变化，不作为新页面或恢复进展"),
        ("planning_unchanged", "共同规划：结构内容值未变", "执行后共同身份与已知内容和值均未变化"),
        ("planning_unknown", "共同规划：结果未确认", "来源或保护边界中断、目的页不稳定或值未知，未授予进展收益"),
        ("planning_route_mismatches", "共同规划：路径目的页不符", "执行已知返回动作后未到达预期页面，有限失败预算阻止反复走坏边"),
        ("planning_replay_work_planned", "路径到达后继续规划路由", "图路由到达目标页后继续沿计划路径推进次数"),
        ("planning_replay_work_new_frontier", "路径到达后触发新前沿动作", "图路由到达目标页后实际选择未尝试前沿分支次数"),
        ("planning_replay_work_repeated", "路径到达后落入重复/耗尽", "图路由到达目标页后无可用新前沿而转入重复或退避次数"),
        ("planning_replay_work_interrupted", "路径到达后归因中断", "图路由到达目标页后在下一步决策前被保护边界或中断打断次数"),
        ("blocked_actions", "执行前安全阻断", "被执行边界拒绝的操作计划数，非注入动作或目标应用缺陷"),
        ("blocked_destructive", "已知破坏性目标阻断", "共享语义规则识别出的破坏性点击计划阻断数"),
        ("blocked_background", "前台归属阻断", "执行起始或最终注入前状态不属于目标前台时阻断的操作数"),
        ("blocked_restart", "全局禁止重启阻断", "共同执行边界拒绝的重启请求数；不是已发生的重启"),
        ("blocked_protected", "保护场景许可阻断", "缺少当前专用动作许可或尝试解析保护控件时拒绝的请求数"),
        ("blocked_missing_policy", "缺少执行许可阻断", "未提供运行级许可而被拒绝的请求数"),
        ("exploration_progress_observations", "后续语义树变化观察",
         "后续有效语义树发生变化的观察次数；不能证明点击因果或业务成功"),
        ("exploration_no_progress", "执行后无进展观察",
         "动作执行成功后，下一有效语义树不变的观察次数"),
        ("exploration_no_progress_reclassified", "外部返回后重分类观察",
         "早期无变化观察在确认外部往返后重新归类的次数；仅校正对应执行的普通避让预算，保留原观察计数，不代表业务进展"),
        ("exploration_outcome_interruptions", "结果归因中断",
         "归因中断事件次数（含非普通动作、执行失败、专用 gate 打断、未知等）"),
        ("exploration_protected_entries", "普通动作关联保护入口",
         "已执行成功的普通动作与随后识别的保护场景关联次数；非保护场景点击次数"),
        ("exploration_protected_returns", "保护场景往返观察",
         "仅在后续 gate 放行后，可读普通观察确认回到原语义页且值状态相同的次数；不代表卡死或恢复成功"),
        ("exploration_protected_transitions", "保护后普通观察变化",
         "后续 gate 放行后，保护场景之后出现不同可读普通观察的次数；不能证明点击因果或业务成功"),
        ("exploration_protected_avoided", "保护入口过滤目标数量",
         "因保护往返退避被 selector 过滤的目标数量；每次普通观察每目标最多计一次，非实际点击次数；已计入过滤目标总数"),
        ("exploration_avoided_targets", "过滤目标数量",
         "被 selector 过滤的目标总数（含保护入口过滤）；每次普通观察每目标最多计一次，非实际点击次数"),
        ("target_readiness_waits", "目标就绪等待观察",
         "等待观察次数，非动作数"),
        ("target_readiness_ready", "目标局部稳定通过",
         "目标连续两次局部稳定通过数，非执行成功数"),
        ("target_readiness_cancelled", "目标就绪取消计划",
         "目标缺失、歧义、遮挡、身份变化、持续位移或超预算等取消的计划数"),
        ("target_readiness_interruptions", "目标就绪计划中断",
         "专用场景、优先动作、来源丢失或运行结束等打断的未执行计划数"),
        ("preparation_cancelled", "准备失败退避计划",
         "未注入的候选准备取消次数；与执行后无进展分开计量，非 App 卡死"),
        ("preparation_scope_cancellations", "候选变化中止等待计划",
         "同一来源的候选范围改变，取消尚未执行计划的次数；非页面覆盖或 App 卡死"),
        ("preparation_delivery_failures", "执行入口确认未尝试输入",
         "当前已准备计划的独立前台回执确认零输入尝试；不含重复、过期或缺失回执，非点击失败率"),
        ("preparation_waits", "候选退避等待观察",
         "候选都在短期退避时的等待记录数，非点击次数或耗时"),
        ("preparation_budget_exits", "准备预算退出请求",
         "连续无法准备候选后请求安全返回的次数；非已执行返回或恢复成功"),
        ("preparation_retry_releases", "候选退避到期记录",
         "退避到期批次记录数，非候选数或成功动作数"),
        ("preparation_execution_resets", "执行反馈结束准备预算",
         "后续执行反馈结束已有准备失败预算的次数；不表示动作成功或页面进展"),
        ("preparation_recovery_retained", "返回后保留准备失败状态",
         "恢复命令成功后仍等待进展确认的记录数；非恢复失败或 App 卡死"),
        ("preparation_recovery_escalations", "准备失败后的有限恢复升级",
         "持续准备失败轮次触发现有恢复阶梯的请求数；不等于已恢复或 App 卡死"),
        ("preparation_progress_resets", "确认进展后结束准备预算",
         "语义进展或关联恢复确认后释放准备失败状态的次数；非命令返回次数"),
        ("candidate_preparation_prioritized", "准备约束参与候选优先选择",
         "同一观察中存在立即拒绝候选时，优先保留其他候选的决策次数；非点击、就绪或覆盖次数"),
        ("candidate_preparation_fallbacks", "候选准备全部拒绝回退",
         "已检查候选均立即拒绝时保留原候选及有限恢复的次数；非恢复成功次数"),
    )
    rows = []
    for key, label, scope in metrics:
        if key not in summary:
            continue
        value = summary[key]
        count = str(value) if type(value) is int and value >= 0 else "未记录"
        rows.append("| %s | %s | %s |" % (label, count, scope))
    if not rows:
        return []
    return [
        "## 普通探索反馈计量",
        "",
        "仅展示 summary 中已记录的字段，缺失字段不补零；这些诊断指标不计为 App 缺陷或全局 hang_recovered。",
        "",
        "| 指标 | 计数 | 计量口径 |",
        "| --- | --- | --- |",
        *rows,
        "",
    ]


def recovery_verification_rows(summary):
    if not isinstance(summary, dict):
        return []
    metrics = (
        ("recovery_episodes_started", "恢复轮次开始", "发起的恢复轮次数，非目标 App 卡死次数"),
        ("recovery_episodes_recovered", "后验确认离开原状态",
         "后续连续有效观察显示离开原状态的轮次数；不能证明业务成功或动作因果"),
        ("recovery_episodes_not_recovered", "后验未恢复",
         "后验验证记为未恢复的轮次数；不能据此判定目标 App 卡死"),
        ("recovery_episodes_failed", "恢复执行失败", "恢复执行失败的轮次数，非目标 App 崩溃次数"),
        ("recovery_episodes_unknown", "恢复结果未知", "没有足够证据确认恢复结果的轮次数"),
        ("recovery_episodes_interrupted", "恢复验证中断", "后验验证被打断的轮次数，不计为恢复成功"),
        ("recovery_duration_ms", "恢复累计耗时（ms）", "记录的恢复累计耗时，单位为毫秒；非 App 卡死时长"),
        ("recovery_verification_waits", "恢复后验验证等待观察", "验证等待观察次数，非动作数或恢复成功数"),
    )
    rows = []
    for key, label, scope in metrics:
        if key not in summary:
            continue
        value = summary[key]
        count = str(value) if type(value) is int and value >= 0 else "未记录"
        rows.append("| %s | %s | %s |" % (label, count, scope))
    if not rows:
        return []
    return [
        "## 恢复后验验证计量",
        "",
        "口径版本 recovery_outcome_version=1。仅展示 summary 中已记录的字段，缺失字段不补零；无效值显示为未记录。",
        "recovered 仅表示后续连续有效观察显示离开原状态；重启 commands_returned 不等于恢复成功。"
        "旧 hang_detected.recovered 或 hang_recovered 不作为后验恢复成功依据；这些计量不代表目标 App hang/crash，也不计为目标 App 缺陷。",
        "",
        "| 指标 | 计量值 | 计量口径 |",
        "| --- | --- | --- |",
        *rows,
        "",
    ]


def ad_exit_rows(summary):
    if not isinstance(summary, dict):
        return []
    metrics = (
        ("ad_exit_close_requests", "广告关闭请求", "包含首次和重试请求，不代表实际注入或广告退出"),
        ("ad_exit_close_retries", "广告关闭重试请求", "关闭请求中的重试子集，不能重复相加"),
        ("ad_exit_visual_probes", "广告视觉关闭识别", "仅在广告专用路径识别截图；观察次数不是广告数或点击数"),
        ("ad_exit_visual_close_requests", "广告视觉关闭请求", "关闭请求中的视觉证据子集，不代表实际执行或广告已退出"),
        ("ad_exit_loading_waits", "广告关闭加载等待", "有界加载窗内的观察次数，不是广告数量"),
        ("ad_exit_disabled_observations", "广告禁用关闭观察", "加载等待中的明确禁用观察子集，不是实际点击或广告数量"),
        ("ad_exit_effect_waits", "广告命令后观察等待", "成功命令后的观察次数，不是恢复成功"),
        ("ad_exit_back_requests", "广告返回请求", "专用返回请求，非确认退出"),
        ("ad_exit_restart_requests", "广告重启请求", "实际重启尝试仍以 restart_attempts 及来源计量为准"),
        ("ad_exit_successful_commands", "广告命令成功回执", "命令返回成功，不代表广告已关闭或业务进展"),
        ("ad_exit_unsuccessful_commands", "广告命令未成功回执", "包含被取消或拒绝的命令，不能全算执行异常或目标 App 缺陷"),
    )
    rows = []
    for key, label, scope in metrics:
        if key in summary:
            value = summary[key]
            count = str(value) if type(value) is int and value >= 0 else "未记录"
            rows.append("| %s | %s | %s |" % (label, count, scope))
    if not rows:
        return []
    return ["## 广告专用退出计量", "", "口径版本 ad_exit_version=1，视觉计量 ad_visual_close_version=1；缺失字段不补零。请求、命令返回和后验恢复分别计量。", "",
            "| 指标 | 计量值 | 计量口径 |", "| --- | --- | --- |", *rows, ""]


def restart_rows(summary):
    if not isinstance(summary, dict):
        return []
    labels = {
        "restart_attempts": "实际重启尝试",
        "restart_commands_returned": "重启命令返回",
        "restart_execution_failures": "重启执行异常",
        "restart_unspecified": "来源未明确的尝试",
        "relaunch_yield_windows": "重启后30s产出观察窗口",
        "relaunch_zero_yield_windows": "重启后30s零新增结构产出窗口",
        "relaunch_yield_novel_pages": "重启窗口内新页面族数",
        "relaunch_yield_novel_edges": "重启窗口内新结构边数",
    }
    rows = []
    for key in (*labels, *sorted(k for k in summary if isinstance(k, str) and k.startswith("restart_source_"))):
        if key not in summary:
            continue
        value = summary[key]
        count = str(value) if type(value) is int and value >= 0 else "未记录"
        label = labels.get(key, "来源：" + key.removeprefix("restart_source_"))
        rows.append("| %s | %s |" % (label, count))
    if not rows:
        return []
    return ["## 重启执行计量", "", "每次进入 terminate→launch 边界计一次；命令返回不代表前台、业务恢复或缺陷。来源行是尝试次数的分项，不能再次相加。旧日志未记录的字段不补零。", "",
            "| 指标 | 计数 |", "| --- | --- |", *rows, ""]


def write_report(out, bundle_id, since, until, crashes, groups, unmatched, summary, timeouts, device, app, source_diagnostics=None):
    reports_dir = os.path.join(out, "reports")
    os.makedirs(reports_dir, exist_ok=True)
    for crash in crashes:
        shutil.copy2(crash["path"], os.path.join(reports_dir, crash["file"]))
    crash_count = sum(1 for crash in crashes if crash["kind"] == "crash")
    jetsam_count = sum(1 for crash in crashes if crash["kind"] == "jetsam")
    hang_count = sum(1 for crash in crashes if crash["kind"] == "hang")
    counted = []
    if isinstance(summary, dict):
        for kind in CRASH_KINDS:
            value = summary.get(kind, 0)
            counted.append(value if isinstance(value, int) and not isinstance(value, bool) else 0)
    runner_exits = sum(counted)
    raw_timeouts = summary.get("action_timeout", 0) if isinstance(summary, dict) else 0
    action_timeouts = raw_timeouts if isinstance(raw_timeouts, int) and not isinstance(raw_timeouts, bool) else 0
    since_text = _local_text(since)
    until_text = _local_text(until)
    device_info = {key: device.get(key) or "" for key in ("name", "model", "system", "udid")}
    app_info = {
        "name": app.get("name") or "",
        "bundle_id": app.get("bundle_id") or bundle_id,
        "version": app.get("version") or "",
        "build": app.get("build") or "",
    }
    data = {
        "bundle_id": bundle_id,
        "device": device_info,
        "app": app_info,
        "since": since_text,
        "until": until_text,
        "runner": summary,
        "crash_count": crash_count,
        "jetsam_count": jetsam_count,
        "hang_count": hang_count,
        "groups": [
            {
                "type": items[0]["type"],
                "signature": items[0]["signature"],
                "count": len(items),
                "times": [_local_text(item["time"]) for item in items],
                "files": ["reports/" + item["file"] for item in items],
                "message": items[0]["message"],
                "frames": items[0]["frames"],
                "steps": next((item["steps"] for item in items if item["steps"]), []),
            }
            for items in groups
        ],
        "exits_without_report": [{"kind": item["kind"], "time": _local_text(item["moment"]), "steps": item["steps"]} for item in unmatched],
        "timeouts": [
            {
                "time": _local_text(item["moment"]),
                "steps": item["steps"],
                # Keep the logged diagnostics intact; Markdown validates only for display.
                **{key: item[key] for key in ("action", "result", "app_state", "timeout_ms", "timing") if key in item},
            }
            for item in timeouts
        ],
    }
    if source_diagnostics is not None:
        data["observation_source"] = source_diagnostics
    json_target = os.path.join(out, "crash-report.json")
    json_tmp = json_target + ".tmp.%d" % os.getpid()
    with open(json_tmp, "w", encoding="utf-8") as handle:
        json.dump(data, handle, ensure_ascii=False, indent=2)
    os.replace(json_tmp, json_target)

    lines = [
        "# 崩溃报告",
        "",
        "## 测试机型",
        "",
        *table_rows([
            ("名称", device_info["name"]),
            ("机型", device_info["model"]),
            ("系统", device_info["system"]),
            ("UDID", device_info["udid"]),
        ]),
        "",
        "## 被测应用",
        "",
        *table_rows([
            ("名称", app_info["name"]),
            ("Bundle ID", app_info["bundle_id"]),
            ("版本", version_text(app_info)),
        ]),
        "",
        "时间 %s 至 %s。" % (since_text, until_text),
        "",
        "| 项目 | 次数 |",
        "| --- | --- |",
        "| 崩溃日志 | %d |" % crash_count,
        "| 内存超限 | %d |" % jetsam_count,
        *(["| 卡顿/CPU异常 | %d |" % hang_count] if hang_count else []),
        "| 不同崩溃点 | %d |" % len(groups),
        "| Runner 检测到进程退出 | %d |" % runner_exits,
        "| 动作超时 | %d |" % action_timeouts,
        "",
    ]
    lines += form_recovery_rows(summary)
    lines += exploration_feedback_rows(summary)
    lines += ad_exit_rows(summary)
    lines += restart_rows(summary)
    lines += recovery_verification_rows(summary)
    if source_diagnostics is not None:
        lines += _source_report.source_diagnostic_rows(source_diagnostics)
    for number, items in enumerate(groups, 1):
        head = items[0]
        label = head.get("type") if isinstance(head, dict) else ""
        times = [_local_text(item["time"]) for item in items]
        files = ["reports/" + item["file"] for item in items]
        message = head.get("message") if isinstance(head, dict) else ""
        frames = head.get("frames") if isinstance(head, dict) else []
        steps = next((item["steps"] for item in items if item.get("steps")), [])
        lines += ["## %d. %s（%d 次）" % (number, label if isinstance(label, str) else "", len(items)), ""]
        lines.append("时间：%s。日志：%s。" % ("、".join(times), "、".join("`%s`" % name for name in files)))
        if message:
            lines += ["", "系统信息：%s" % message]
        if frames:
            lines += ["", "```text"] + list(frames) + ["```"]
        if steps:
            lines += ["", "崩溃前的操作："] + [""] + steps_rows(steps)
        lines.append("")
    if data["exits_without_report"]:
        lines += ["## 进程退出但没有找到系统日志", "", "可能是被系统正常回收、被其他进程结束，或日志还没写出。", ""]
        for item in unmatched:
            lines += ["- %s，%s" % (_local_text(item["moment"]), item["kind"])]
        lines.append("")
    if timeouts:
        lines += [
            "## 动作超时",
            "",
            "以下为 Runner 记录的动作预算与观测阶段耗时；超预算本身不能证明 App 卡死，也不能据此推断 quiescence 等待。",
            "",
        ]
        for item in timeouts:
            lines += ["%s：" % _local_text(item["moment"]), ""] + timeout_rows(item) + [""] + steps_rows(item["steps"]) + [""]
    md_target = os.path.join(out, "crash-report.md")
    md_tmp = md_target + ".tmp.%d" % os.getpid()
    with open(md_tmp, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines))
    os.replace(md_tmp, md_target)
    summary_payload = {
        "bundle_id": bundle_id,
        "crashes": sum(1 for c in crashes if c.get("kind") == "crash"),
        "jetsam": sum(1 for c in crashes if c.get("kind") == "jetsam"),
        "hangs": sum(1 for c in crashes if c.get("kind") == "hang"),
        "signatures": len(groups),
        "groups": [
            {
                "count": len(items),
                "kind": items[0].get("kind", "crash") if items else "crash",
                "type": items[0].get("type", "") if items else "",
                "signature": items[0].get("signature", "") if items else "",
                "frames": list(items[0].get("frames") or [])[:3] if items else [],
            }
            for items in groups
        ],
    }
    json_target = os.path.join(out, "crash-summary.json")
    json_tmp = json_target + ".tmp.%d" % os.getpid()
    with open(json_tmp, "w", encoding="utf-8") as handle:
        json.dump(summary_payload, handle, ensure_ascii=False, indent=2)
    os.replace(json_tmp, json_target)
    return data
