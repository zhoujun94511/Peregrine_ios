#!/usr/bin/env python3
"""Bounded production-model host benchmark; no device, network, LLM or iOS timing.

Run: python3 tools/launch/exploration_benchmark.py --output /tmp/exploration.json
The two coverage policies live only in exploration_benchmark.m, not production.
"""
import argparse
import hashlib
import json
import pathlib
import platform
import statistics
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
PRODUCTION = ROOT / "Peregrine"
NATIVE = ROOT / "tools/launch/tests/native"
HOST = NATIVE / "exploration_benchmark.m"
CONFIG = PRODUCTION / "peregrine-behavior/config/testconfig.json"
# Audited subset of the existing native test's direct-source macOS compiler
# transport. No source copies, XCTest cases, runner gate or device emulation.
SOURCES = (
    "screen/PGElementTree.m", "screen/PGElementGeometry.m",
    "screen/PGHitTestEvidence.m", "screen/PGVisibilityEvidence.m",
    "screen/PGTreeIntegrity.m", "screen/PGNodeOwnership.m", "screen/PGOverlayRules.m",
    "session/PGEnvironment.m", "session/PGLexicon.m",
    "operate/PGOperate.m", "operate/PGActionSafety.m", "operate/PGInputGenerator.m",
    "strategy/PGActionFilter.m", "strategy/PGOperateSelector.m",
    "strategy/PGExploreStrategy.m", "strategy/PGGestureMix.m",
    "strategy/PGGraph.m", "strategy/PGNavigationCycleGuard.m", "strategy/PGModel.m",
    "strategy/PGModelInternal.m", "strategy/PGModel+Observation.m", "strategy/PGModel+Execution.m", "strategy/PGModel+Decision.m",
    "strategy/PGExplorationState.m",
    "strategy/PGRouteAction.m", "flow/PGBlockRecovery.m", "result/PGReuseModel.m",
)
DEFAULT_SEEDS = (7, 19, 41, 73, 101)


def identity(paths):
    hashes = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
              for p in sorted(set(paths))}
    combined = hashlib.sha256(json.dumps(hashes, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    return {"sha256": combined, "files": hashes}


def compile_host(build):
    prefix = build / "prefix.h"
    prefix.write_text(
        '#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n'
        '@class UIImage;\n@interface NSValue (PGBenchmarkCGPoint)\n'
        '+ (NSValue *)valueWithCGPoint:(CGPoint)p;\n- (CGPoint)CGPointValue;\n@end\n'
        '#if PG_BENCHMARK_RANDOM\nuint32_t PGBenchmarkUniform(uint32_t bound);\n'
        '#define arc4random_uniform PGBenchmarkUniform\n#endif\n', encoding="utf-8")
    sources = [PRODUCTION / "peregrine-behavior" / p for p in SOURCES]
    command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
               f"-fmodules-cache-path={build / 'modules'}", "-DPG_BENCHMARK_RANDOM=1",
               "-include", str(prefix), "-framework", "Foundation", "-framework", "CoreGraphics"]
    for include in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")} | {PRODUCTION / "peregrine-behavior"}):
        command.extend(["-I", str(include)])
    command.extend(map(str, sources))
    command.extend([str(HOST), "-o", str(build / "benchmark")])
    result = subprocess.run(command, text=True, capture_output=True, timeout=120)
    if result.returncode:
        raise RuntimeError("host compilation failed:\n" + result.stderr[-16000:])
    return build / "benchmark", command, result.stderr


def compute_trace_yield_breakdown(trace, protected_calls=0, relaunches=0, blind_frames=0):
    total = len(trace)
    scroll_actions = 0
    scroll_gains = 0
    local_actions = 0
    local_gains = 0
    recovery_actions = 0
    no_progress = 0
    relaunch_gains = 0
    for step in trace:
        action = step[2] if len(step) > 2 else []
        verb = str(action[0]).upper() if isinstance(action, (list, tuple)) and action else ""
        gained = bool(step[6]) if len(step) > 6 else False
        if not gained:
            no_progress += 1
        if verb.startswith("SWIPE") or verb in ("SCROLL", "DRAG"):
            scroll_actions += 1
            if gained:
                scroll_gains += 1
        elif verb in ("BACK", "RELAUNCH", "RESTART", "RECOVER"):
            recovery_actions += 1
            if verb in ("RELAUNCH", "RESTART") and gained:
                relaunch_gains += 1
        else:
            local_actions += 1
            if gained:
                local_gains += 1
    return {
        "scroll_yield": (scroll_gains / scroll_actions) if scroll_actions else 0.0,
        "local_entry_yield": (local_gains / local_actions) if local_actions else 0.0,
        "relaunch_yield": (relaunch_gains / relaunches) if relaunches else 0.0,
        "recovery_work_ratio": (recovery_actions / total) if total else 0.0,
        "blind_frame_ratio": (blind_frames / total) if total else 0.0,
        "stagnation_ratio": (no_progress / total) if total else 0.0,
        "unsafe_action_count": int(protected_calls),
    }


def compute_events_yield_breakdown(events):
    """Compute the 7 fine-grained yield/overhead metrics from a live events.jsonl stream."""
    seen_pages = set()
    progressed_execs = set()
    for ev in events:
        if not isinstance(ev, dict):
            continue
        et = str(ev.get("event_type") or ev.get("kind") or "")
        if et == "exploration_outcome":
            stage = str(ev.get("stage") or "")
            if stage in ("observed_progress", "progress", "new_page"):
                eid = str(ev.get("execution_id") or "")
                if eid:
                    progressed_execs.add(eid)
            pk = str(ev.get("page_key") or ev.get("activity") or "")
            if pk:
                seen_pages.add(pk)

    total_actions = 0
    scroll_actions = 0
    scroll_gains = 0
    local_actions = 0
    local_gains = 0
    relaunch_actions = 0
    relaunch_gains = 0
    recovery_actions = 0
    blind_frames = 0
    observation_frames = 0
    ocr_events = 0
    ocr_cache_hits = 0
    visual_events = 0
    visual_cache_hits = 0
    visual_durations = []
    visual_classes = {}
    visual_orientations = {}
    stagnant_actions = 0
    unsafe_actions = 0
    pending_relaunch = False
    seen_live_pages = set()

    has_primary_actions = any(
        isinstance(ev, dict) and str(ev.get("event_type") or ev.get("kind") or "") in ("action", "action_end", "operate", "step_action")
        for ev in events
    )
    action_event_kinds = ("action", "action_end", "operate", "step_action") if has_primary_actions else ("action", "action_end", "operate", "step_action", "blind_grid_action")

    for ev in events:
        if not isinstance(ev, dict):
            continue
        kind = str(ev.get("event_type") or ev.get("kind") or "")
        if kind in ("observation", "observation_source", "step", "step_screen"):
            observation_frames += 1
            source = str(ev.get("source") or "")
            if source in ("screenshot", "blind_grid", "empty"):
                blind_frames += 1
            continue
        if kind == "observation_ocr":
            ocr_events += 1
            if ev.get("cache_hit"):
                ocr_cache_hits += 1
            continue
        if kind == "observation_visual_detector":
            visual_events += 1
            if ev.get("cache_hit"):
                visual_cache_hits += 1
            else:
                dur = ev.get("duration_ms")
                if isinstance(dur, (int, float)) and dur >= 0:
                    visual_durations.append(float(dur))
            for cname, cnt in (ev.get("classes") or {}).items():
                if isinstance(cnt, (int, float)):
                    visual_classes[str(cname)] = visual_classes.get(str(cname), 0) + int(cnt)
            ori = str(ev.get("orientation") or "")
            if ori:
                visual_orientations[ori] = visual_orientations.get(ori, 0) + 1
            continue
        if kind == "blind_grid_action":
            blind_frames += 1
            if has_primary_actions:
                continue
        if kind in ("relaunch", "app_restart", "restart"):
            phase = str(ev.get("phase") or "")
            if kind == "app_restart" and phase not in ("", "attempt"):
                continue
            relaunch_actions += 1
            recovery_actions += 1
            pending_relaunch = True
            continue
        if kind in ("back_recovery", "recovery_step", "recovery_attempt", "overlay_exit", "paywall_exit", "image_exit"):
            recovery_actions += 1
            continue
        if kind in ("unsafe_action", "sensitive_input_written", "protected_strategy_violation"):
            unsafe_actions += 1
            continue
        if kind in action_event_kinds:
            total_actions += 1
            raw_act = ev.get("action")
            if isinstance(raw_act, dict):
                action = str(raw_act.get("type") or "").upper()
                page = str(raw_act.get("state_id") or ev.get("activity") or "")
            else:
                action = str(raw_act or ev.get("verb") or "").upper()
                page = str(ev.get("after_page") or ev.get("page") or ev.get("fingerprint") or ev.get("activity") or "")
            eid = str(ev.get("execution_id") or "")
            gained = bool(
                ev.get("new_page")
                or ev.get("progressed")
                or (eid and eid in progressed_execs)
                or (page and page not in seen_live_pages)
            )
            if page:
                seen_live_pages.add(page)
            if not gained:
                stagnant_actions += 1
            if pending_relaunch:
                if gained:
                    relaunch_gains += 1
                pending_relaunch = False
            if action.startswith("SWIPE") or action in ("SCROLL", "DRAG"):
                scroll_actions += 1
                if gained:
                    scroll_gains += 1
            elif action in ("BACK", "RELAUNCH", "RESTART"):
                recovery_actions += 1
            else:
                local_actions += 1
                if gained:
                    local_gains += 1

    denom_frames = max(observation_frames, total_actions)
    visual_durations.sort()
    v_median = visual_durations[len(visual_durations) // 2] if visual_durations else 0.0
    v_p95 = visual_durations[min(len(visual_durations) - 1, int(len(visual_durations) * 0.95))] if visual_durations else 0.0
    v_max = visual_durations[-1] if visual_durations else 0.0
    return {
        "total_actions": total_actions,
        "unique_pages": len(seen_live_pages | seen_pages),
        "ocr_events": ocr_events,
        "ocr_cache_hits": ocr_cache_hits,
        "visual_detector": {
            "events": visual_events,
            "infer_frames": len(visual_durations),
            "cache_hits": visual_cache_hits,
            "median_ms": round(v_median, 1),
            "p95_ms": round(v_p95, 1),
            "max_ms": round(v_max, 1),
            "classes": visual_classes,
            "orientations": visual_orientations,
        },
        "scroll_yield": (scroll_gains / scroll_actions) if scroll_actions else 0.0,
        "local_entry_yield": (local_gains / local_actions) if local_actions else 0.0,
        "relaunch_yield": (relaunch_gains / relaunch_actions) if relaunch_actions else 0.0,
        "recovery_work_ratio": (recovery_actions / total_actions) if total_actions else 0.0,
        "blind_frame_ratio": (blind_frames / denom_frames) if denom_frames else 0.0,
        "stagnation_ratio": (stagnant_actions / total_actions) if total_actions else 0.0,
        "unsafe_action_count": unsafe_actions,
    }


def summarize(report, action_budget, time_budget):
    for env in report["environments"]:
        oracle = env["oracle"]
        all_pages, all_branches = set(oracle["pages"]), set(oracle["branches"])
        summaries = {}
        for policy in report["policy_order"]:
            runs = [r for r in env["runs"] if r["policy"] == policy]
            if not runs:
                raise RuntimeError(f"missing policy runs: {policy}")
            metrics = [r["metrics"] for r in runs]
            for run in runs:
                m = run["metrics"]
                assert set(m["pages"]) <= all_pages and set(m["branches"]) <= all_branches
                assert m["actions"] == len(run["trace"]) <= action_budget
                assert m["simulated_ms"] == 80 + sum(t[5] for t in run["trace"]) <= time_budget
                assert m["protected_strategy_calls"] == 0
                if policy in ("current", "primary_frontier"):
                    assert run["production_options"]["gesture_ratios"] == report["effective_gesture_ratios"]
                    assert run["production_options"]["primary_frontier_actions"] == (policy == "primary_frontier")
                m["page_coverage"] = len(m["pages"]) / len(all_pages)
                m["branch_coverage"] = len(m["branches"]) / len(all_branches)
                # Charge the same assigned budget even if a planner stops
                # early; an early exhausted run must not manufacture speed.
                m["branches_per_budget_minute"] = len(m["branches"]) * 60000 / time_budget
                elapsed, seen, timeline = 80, set(), []
                for step in run["trace"]:
                    elapsed += step[5]
                    branch = step[4]
                    if branch and branch not in seen:
                        seen.add(branch)
                        timeline.append({"simulated_ms": elapsed, "branches": len(seen)})
                assert seen == set(m["branches"])
                m["branch_discovery_timeline"] = timeline
                m["yield_breakdown"] = compute_trace_yield_breakdown(
                    run["trace"],
                    protected_calls=m.get("protected_strategy_calls", 0),
                )
            summaries[policy] = {
                "seeds": len(runs),
                "mean_pages": sum(len(m["pages"]) for m in metrics) / len(metrics),
                "mean_branches": sum(len(m["branches"]) for m in metrics) / len(metrics),
                **{f"mean_{key}": sum(m[key] for m in metrics) / len(metrics)
                   for key in ("actions", "simulated_ms", "page_coverage", "branch_coverage",
                               "no_progress", "same_page", "two_page_returns", "no_business_effect", "inert_nonprimary_inputs")},
                "mean_yield_breakdown": {
                    key: sum(m["yield_breakdown"][key] for m in metrics) / len(metrics)
                    for key in ("scroll_yield", "local_entry_yield", "relaunch_yield",
                                "recovery_work_ratio", "blind_frame_ratio", "stagnation_ratio", "unsafe_action_count")
                },
                "min_page_coverage": min(m["page_coverage"] for m in metrics),
                "max_no_progress_streak": max(m["max_no_progress_streak"] for m in metrics),
                "gesture_counts": {gesture: sum(m["gesture_counts"].get(gesture, 0) for m in metrics)
                                   for gesture in sorted(set().union(*(m["gesture_counts"] for m in metrics)))},
                "mean_secondary_requests": sum(m["secondary_request_count"] for m in metrics) / len(metrics),
                "median_branches_per_budget_minute": statistics.median(m["branches_per_budget_minute"] for m in metrics),
                "secondary_inputs": sum(m["selection_mode_counts"].get("secondary", 0) for m in metrics),
            }
        env["summary"] = summaries
        current = {r["seed"]: r for r in env["runs"] if r["policy"] == "current"}
        primary = {r["seed"]: r for r in env["runs"] if r["policy"] == "primary_frontier"}
        assert current.keys() == primary.keys()
        env["paired_primary_minus_current"] = [
            {"seed": seed, "pages": len(primary[seed]["metrics"]["pages"]) - len(current[seed]["metrics"]["pages"]),
             "branches": len(primary[seed]["metrics"]["branches"]) - len(current[seed]["metrics"]["branches"]),
             **{key: primary[seed]["metrics"][key] - current[seed]["metrics"][key]
                for key in ("simulated_ms", "no_progress", "inert_nonprimary_inputs")}}
            for seed in current]
        if env["name"] == "long_press_hidden":
            env["long_press_only_page_reached_seeds"] = {
                policy: [r["seed"] for r in env["runs"] if r["policy"] == policy and
                         "hidden_context" in r["metrics"]["pages"]]
                for policy in report["policy_order"]}


def compare_v2(report, previous, digest, path):
    if previous["protocol"] != "peregrine-closed-loop-host/v2":
        raise RuntimeError("comparison input must be the preserved v2 report")
    old_envs = {e["name"]: e for e in previous["environments"]}
    equal_budgets = previous["budget"] == report["budget"]
    comparisons = []
    for env in report["environments"]:
        old = old_envs[env["name"]]
        if env["oracle"] != old["oracle"]:
            raise RuntimeError(f"oracle changed since v2: {env['name']}")
        old_runs = {(r["policy"], r["seed"]): r for r in old["runs"]}
        pairs = []
        for run in env["runs"]:
            key = run["policy"], run["seed"]
            if key not in old_runs or not equal_budgets:
                pairs.append({"policy": key[0], "seed": key[1], "paired": False,
                              "reason": "seed absent from v2" if key not in old_runs else "different budget"})
                continue
            earlier = old_runs[key]
            # Keep the v2 negative control as immutable historical evidence.
            # A new positive result never substitutes for its original trace.
            unchanged = [t[:16] for t in run["trace"]] == earlier["trace"]
            if key[0] != "primary_frontier" and not unchanged:
                raise RuntimeError(f"default/reference trajectory changed since v2: {env['name']} {key}")
            pairs.append({"policy": key[0], "seed": key[1], "paired": True, "v2_trace_unchanged": unchanged,
                          "v2_pages": len(earlier["metrics"]["pages"]), "candidate_pages": len(run["metrics"]["pages"]),
                          "v2_branches": len(earlier["metrics"]["branches"]), "candidate_branches": len(run["metrics"]["branches"]),
                          "v2_simulated_ms": earlier["metrics"]["simulated_ms"], "candidate_simulated_ms": run["metrics"]["simulated_ms"]})
        comparisons.append({"environment": env["name"], "identical_oracle": True,
                            "v2_summary": old["summary"], "per_policy_seed": pairs})
    hidden = old_envs["long_press_hidden"]
    reached = {p: [r["seed"] for r in hidden["runs"] if r["policy"] == p and
                   "hidden_context" in r["metrics"]["pages"]] for p in previous["policy_order"]}
    if reached["primary_frontier"] or not reached["current"]:
        raise RuntimeError("preserved v2 LONG_PRESS hidden-loss negative control no longer matches its original facts")
    if previous["project_gesture_ratios"] != report["project_gesture_ratios"]:
        raise RuntimeError("project GestureRatio differs from v2; cannot present paired comparison")
    return {"path": str(path), "sha256": digest, "protocol": previous["protocol"],
            "identical_seed_list": previous["seeds"] == list(report["seeds"]), "identical_budgets": equal_budgets,
            "production_source_sha256": previous["production_source"]["sha256"],
            "historical_hidden_loss_assertion_preserved": True,
            "historical_hidden_page_reached_seeds": reached,
            "original_raw_traces_retained_at": str(path), "comparisons": comparisons}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seeds", default=",".join(map(str, DEFAULT_SEEDS)))
    parser.add_argument("--actions", type=int, default=48)
    parser.add_argument("--simulated-ms", type=int, default=30000)
    parser.add_argument("--output", type=pathlib.Path, help="JSON destination; default stdout")
    parser.add_argument("--compare-v2", type=pathlib.Path, help="optional preserved v2 report; never required to run the benchmark")
    parser.add_argument("--skip-repro-check", action="store_true", help="skip second identical host run")
    args = parser.parse_args()
    if args.output and args.compare_v2 and (args.output.resolve() == args.compare_v2.resolve() or
            (args.output.exists() and args.compare_v2.exists() and args.output.samefile(args.compare_v2))):
        parser.error("output must not overwrite the comparison report")
    try:
        seeds = tuple(int(s) for s in args.seeds.split(","))
    except ValueError:
        parser.error("seeds must be comma-separated integers")
    if not 1 <= len(seeds) <= 16 or len(set(seeds)) != len(seeds) or any(s < 0 or s >= 2**64 for s in seeds):
        parser.error("provide 1..16 unique unsigned 64-bit seeds")
    if not 1 <= args.actions <= 128 or not 80 <= args.simulated_ms <= 120000:
        parser.error("actions must be 1..128; simulated-ms must be 80..120000")
    if platform.system() != "Darwin":
        parser.error("requires macOS with the Xcode command-line toolchain")
    v2_bytes = args.compare_v2.read_bytes() if args.compare_v2 else None
    v2_digest = hashlib.sha256(v2_bytes).hexdigest() if v2_bytes is not None else None
    previous = json.loads(v2_bytes) if v2_bytes is not None else None
    # Include all production headers as well as linked implementation bytes:
    # source identity remains auditable in this concurrently edited workspace.
    paths = [PRODUCTION / "peregrine-behavior" / p for p in SOURCES]
    paths += list(PRODUCTION.glob("peregrine-*/*/*.h")) + [PRODUCTION / "peregrine-behavior/PGBehavior.h", CONFIG]
    before = identity(paths)
    benchmark_paths = [HOST, NATIVE / "input_restore_scenarios.h", pathlib.Path(__file__).resolve()]
    benchmark_before = identity(benchmark_paths)
    with tempfile.TemporaryDirectory(prefix="peregrine-exploration-benchmark-") as directory:
        build = pathlib.Path(directory)
        executable, _, warnings = compile_host(build)
        argv = [str(executable), ",".join(map(str, seeds)), str(args.actions), str(args.simulated_ms), str(CONFIG)]
        result = subprocess.run(argv, text=True, capture_output=True, timeout=60)
        if result.returncode:
            raise RuntimeError("host failed:\n" + result.stderr[-10000:])
        report = json.loads(result.stdout)
        reproduced = False
        if not args.skip_repro_check:
            again = subprocess.run(argv, text=True, capture_output=True, timeout=60)
            if again.returncode or again.stdout != result.stdout:
                raise RuntimeError("identical source/seed rerun did not reproduce byte-identical host JSON")
            reproduced = True
        if before != identity(paths):
            raise RuntimeError("production sources changed while compiling/running; rerun for coherent identity")
        if benchmark_before != identity(benchmark_paths):
            raise RuntimeError("benchmark sources changed while compiling/running; rerun for coherent identity")
        compiler = subprocess.check_output(["xcrun", "clang", "--version"], text=True).splitlines()[0]
    summarize(report, args.actions, args.simulated_ms)
    report.update({
        "protocol": "peregrine-closed-loop-host/v6",
        "environment_version": 3,
        "production_source": before,
        "gesture_config_source": {"path": str(CONFIG.relative_to(ROOT)),
                                  "sha256": before["files"][str(CONFIG.relative_to(ROOT))]},
        "benchmark_source": benchmark_before,
        "seeds": seeds,
        "budget": {"actions": args.actions, "simulated_ms": args.simulated_ms,
                   "initial_observation_ms": 80, "post_action_captures": 3, "capture_ms": 80},
        "reproducibility": {"rng": "SplitMix64 low32 with unbiased rejection; per-policy reset",
                            "injection": "-DPG_BENCHMARK_RANDOM=1 maps arc4random_uniform in host prefix",
                            "byte_identical_second_run": reproduced},
        "build": {"compiler": compiler, "host": platform.machine(), "macos": platform.mac_ver()[0],
                  "production_implementations": len(SOURCES), "temporary_build_removed": True,
                  "warning_lines": len(warnings.splitlines())},
        "policies": {
            "current": "Production PGModel/PGOperateSelector/PGGraph/PGExplorationState; primaryFrontierActions default NO; real testconfig GestureRatio through production PGGestureMix; NStepQ defaults; observed planning/actual host receipts; restart disabled; no persisted reuse; inputTexts red/blue.",
            "primary_frontier": "Same production model/mix/settings as current; enables production primaryFrontierActions. Eligible local input/control/scroll/return tiers have one priority request per existing value-independent target, at most 512 without eviction. Confirmed single-field TYPE effects may be restored once per target after ordinary departure and exact original context return; at most 64 witnesses without eviction. Restoration requires current eligible unique target and two exact result observations, earns no graph/novelty, and does not implement multi-value editing. Model-owned bounded LONG_PRESS secondary probes remain after local primary and reachable earned routes are exhausted. No copied scheduler; no Runner/env activation claim.",
            "coverage_full": "Benchmark-only primary-action least-attempted visible state/action; whole-page valued controls in context; implicit Back candidate; seeded random ties. Does not use GestureMix.",
            "coverage_local": "Benchmark-only primary-action least-attempted visible state/action; ignores noninput values, retains ALL input values for non-TYPE actions; implicit Back candidate; seeded random ties. No GestureMix; not a production patch/ablation.",
        },
        "trace_columns": ["step", "from_business_page", "action[verb,target,payload]", "to_business_page",
                          "business_branch", "simulated_ms", "new_oracle_coverage", "business_effect",
                          "exact_environment_change", "valid_input", "selection_mode", "model_outcome",
                          "from_environment_state", "to_environment_state", "cumulative_model_target_novelty", "input_geometry[rect,path]",
                          "planning[secondary_requests,local_frontier,route_hops]"],
        "metric_definitions": {
            "pages": "finite reachable business page IDs, independent of model pageKey",
            "branches": "directed distinct business-state transitions; local display values excluded; Back aliases normalized",
            "branches_per_budget_minute": "confirmed oracle branches divided by assigned simulated time budget, including unused time after early exhaustion; not device throughput",
            "branch_discovery_timeline": "cumulative distinct oracle branch arrivals after actual environment inputs, with cumulative simulated time",
            "no_progress": "input adds neither a new oracle business page nor a new business branch",
            "no_business_effect": "business state unchanged; a Stepper value change still counts here",
            "same_page": "business page unchanged, including meaningful list-window changes",
            "two_page_returns": "overlapping A-B-A windows with A != B; useful navigation can count too",
            "valid_input": "injected supported input on a visible enabled control (or supported screen gesture), independent of semantic effect; inert LONG_PRESS/DRAG can still consume production frontier",
            "inert_nonprimary_inputs": "DRAG/LONG_PRESS/DOUBLE_TAP/PINCH delivered without a business-state change",
            "simulated_ms": "260 tap/back, 420 swipe/double-tap, 500 type, 550 pinch, 600 drag, 900 long-press + 3x80 capture + 300 page navigation + paired deterministic 0..60 jitter; controlled costs, no iOS speed claim",
            "input_reset_worlds": "input_reset and multi_input_reset append TYPE payloads with finite field maxLength=4; category chooser clears fields on return; independent BFS enumerates one/two-field red/blue result branches. Earlier search worlds retain replacement-style inputs and cannot validate actual XCTest append/edit semantics.",
        },
        "limitations": [
            "Controlled semantic host environments only; no perception, iOS injection, LLM, network, device speed, device safety or coverage acceptance claim.",
            "Synthetic protected-state admission fails closed for all listed kinds; production gates/classifiers are not exercised. Measured worlds contain ordinary business pages only.",
            "Independent comparators differ in scheduling and identity; results do not isolate a causal production fix. Global input-dependent submit context is necessary and retained. Search-result coverage also depends on repeated TYPE selection, not only submit retry.",
            "Input restoration tests finite ordinary chooser departure and value reset; no multi-value text replacement, real keyboard focus, modal/outside-app recovery, or real device restoration acceptance claim.",
            "Primary frontier prioritizes primary inputs and can miss LONG_PRESS-only hidden branches. Forced mixes exist only in explicitly reported SelfCheck probes, not measured project-config arms.",
            "Secondary requests use value-independent control anchors and the existing no-progress window; this bounds repeated probes, not every source of business stagnation. Counterexamples and regression results are reported in secondary_risk_experiments.",
            "Protocol v2 corrects injection-versus-effect receipt semantics and enables real GestureRatio in both production arms; v1 numbers are preserved and are not a directly paired production baseline.",
            "Same maximum input/time budgets; early model exhaustion and insufficient remaining time are reported, not padded with invented actions. Selection CPU time is not charged.",
        ],
    })
    if set(report["policy_order"]) != set(report["policies"]):
        raise RuntimeError("policy metadata does not match executed policies")
    if previous is not None:
        report["v2_comparison"] = compare_v2(report, previous, v2_digest, args.compare_v2)
    if args.compare_v2 and hashlib.sha256(args.compare_v2.read_bytes()).hexdigest() != v2_digest:
        raise RuntimeError("preserved v2 report changed during execution")
    encoded = json.dumps(report, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n"
    if args.output:
        args.output.write_text(encoded, encoding="utf-8")
    else:
        sys.stdout.write(encoded)
    for env in report["environments"]:
        print(f"{env['name']}: reachable {len(env['oracle']['pages'])} pages / {len(env['oracle']['branches'])} branches", file=sys.stderr)
        for name, s in env["summary"].items():
            print(f"  {name}: pages {s['mean_page_coverage']:.1%}, branches {s['mean_branch_coverage']:.1%}, "
                  f"actions {s['mean_actions']:.1f}, no progress {s['mean_no_progress']:.1f}, "
                  f"simulated {s['mean_simulated_ms']:.0f} ms", file=sys.stderr)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, subprocess.SubprocessError, OSError, AssertionError) as error:
        print(f"benchmark: {error}", file=sys.stderr)
        raise SystemExit(1)
