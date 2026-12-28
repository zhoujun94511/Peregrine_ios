"""Read-only live diagnostics for inputs that have not returned yet.

This is a host observation, not an XCTest interruption or an app-hang verdict.
Feed a complete current event prefix; do not merge unrelated task streams.
"""
from datetime import datetime, timezone
import math


def inflight_actions(events, *, observed_at=None, budget_seconds=8.0):
    if not math.isfinite(budget_seconds) or budget_seconds <= 0:
        raise ValueError('budget_seconds must be positive and finite')
    observed_at = datetime.now(timezone.utc).timestamp() if observed_at is None else observed_at
    if not math.isfinite(observed_at):
        raise ValueError('observed_at must be finite')
    task = None
    pending = {}
    for event in events:
        kind = event.get('event_type')
        if kind == 'task_start':
            task = event.get('task_id')
            pending.clear()
        if task is None or event.get('task_id') != task:
            continue
        execution = event.get('execution_id')
        if kind == 'action_start' and isinstance(execution, str) and execution:
            try:
                timestamp = datetime.fromisoformat(event['timestamp'].replace('Z', '+00:00'))
                if timestamp.tzinfo is None:
                    continue
                started = timestamp.timestamp()
            except (KeyError, ValueError, TypeError, AttributeError, OverflowError):
                continue
            pending[execution] = dict(execution_id=execution, task_id=task,
                started_at=started, phase='unrecorded', action=event.get('action', {}))
        elif kind == 'action_phase':
            # Old logs omit execution_id. Only a single outstanding action can
            # be attributed then; an explicit unmatched ID never falls back.
            if execution is None and len(pending) == 1:
                execution = next(iter(pending))
            if execution in pending:
                pending[execution]['phase'] = event.get('phase', 'unrecorded')
        elif kind == 'action_end':
            pending.pop(execution, None)
        elif kind == 'task_end':
            pending.clear()
            task = None
    result = []
    for row in pending.values():
        elapsed = observed_at - row.pop('started_at')
        if elapsed < 0 or not math.isfinite(elapsed):
            continue
        result.append(dict(row, elapsed_seconds=elapsed,
            over_budget=elapsed > budget_seconds, budget_seconds=budget_seconds,
            diagnosis='input_not_returned', app_hang_confirmed=False))
    return result


def exploration_yield_summary(events, *, window_seconds=30.0):
    """Compute post-relaunch yield windows and replay target work attribution.

    Read-only diagnostic summary aligned with XTest-Nova RelaunchYield and
    ReplayTargetWork metrics.
    """
    if not math.isfinite(window_seconds) or window_seconds <= 0:
        raise ValueError('window_seconds must be positive and finite')
    relaunch_windows = 0
    zero_yield_windows = 0
    relaunch_novel_pages = 0
    relaunch_novel_edges = 0
    active_window = None  # (started_ts, pages, edges)

    replay_work = {
        'planned': 0,
        'new_frontier': 0,
        'repeated': 0,
        'interrupted': 0,
    }

    def _parse_ts(ev):
        raw = ev.get('timestamp')
        if not isinstance(raw, str) or not raw:
            return None
        try:
            dt = datetime.fromisoformat(raw.replace('Z', '+00:00'))
            return dt.timestamp() if dt.tzinfo is not None else None
        except (ValueError, TypeError, OverflowError):
            return None

    def _close_window():
        nonlocal relaunch_windows, zero_yield_windows, relaunch_novel_pages, relaunch_novel_edges, active_window
        if active_window is None:
            return
        _, pages, edges = active_window
        relaunch_windows += 1
        relaunch_novel_pages += pages
        relaunch_novel_edges += edges
        if pages == 0 and edges == 0:
            zero_yield_windows += 1
        active_window = None

    def _reset_task_counters():
        nonlocal relaunch_windows, zero_yield_windows, relaunch_novel_pages, relaunch_novel_edges, active_window
        relaunch_windows = 0
        zero_yield_windows = 0
        relaunch_novel_pages = 0
        relaunch_novel_edges = 0
        active_window = None
        for k in replay_work:
            replay_work[k] = 0

    current_task = None
    saw_task_start = False

    for event in events:
        if not isinstance(event, dict):
            continue
        kind = event.get('event_type')
        ev_task = event.get('task_id')
        if kind == 'task_start':
            saw_task_start = True
            current_task = ev_task
            _reset_task_counters()
            continue
        if saw_task_start:
            if current_task is None or (ev_task is not None and ev_task != current_task):
                continue

        ts = _parse_ts(event)
        if active_window is not None and ts is not None and active_window[0] is not None:
            if (ts - active_window[0]) >= window_seconds:
                _close_window()

        if kind == 'app_restart' and event.get('phase') == 'attempt':
            _close_window()
            active_window = [ts, 0, 0]
        elif kind == 'exploration_planning':
            stage = event.get('stage')
            if stage == 'novelty' and active_window is not None:
                nkind = event.get('kind')
                if nkind == 'page':
                    active_window[1] += 1
                elif nkind == 'edge':
                    active_window[2] += 1
            elif stage == 'replay_work':
                outcome = event.get('outcome')
                if outcome in replay_work:
                    replay_work[outcome] += 1
        elif kind == 'task_end':
            _close_window()
            if saw_task_start:
                current_task = None

    _close_window()
    total_replay = sum(replay_work.values())
    productive_replay = replay_work['planned'] + replay_work['new_frontier']
    return {
        'relaunch_yield': {
            'window_seconds': window_seconds,
            'windows': relaunch_windows,
            'zero_yield_windows': zero_yield_windows,
            'novel_pages': relaunch_novel_pages,
            'novel_edges': relaunch_novel_edges,
        },
        'replay_target_work': {
            **replay_work,
            'total': total_replay,
            'productive_rate': (productive_replay / total_replay) if total_replay > 0 else 0.0,
        },
    }
