#!/usr/bin/env python3
"""Claude Code statusLine helper: records 5-hour and weekly rate limits for Agent Lights.

Claude Code pipes session JSON (including `rate_limits.five_hour` and `rate_limits.seven_day`)
to this script's stdin. It saves remaining % and reset timestamps to
~/.local/state/agent-lights/usage-claude.json and prints a compact status line for Claude's TUI.
Never fails or blocks Claude Code.
"""
from __future__ import annotations

import json
import os
import sys
import time

STATE_DIR = os.environ.get("AGENT_LIGHTS_STATE_DIR") or os.path.expanduser("~/.local/state/agent-lights/sessions")
USAGE_FILE = os.path.join(os.path.dirname(STATE_DIR.rstrip("/")), "usage-claude.json")


def _rem_pct(win) -> int | None:
    if not isinstance(win, dict):
        return None
    used = win.get("used_percentage")
    if used is None or isinstance(used, bool):
        return None
    try:
        u = float(used)
    except (TypeError, ValueError):
        return None
    if 0.0 <= u <= 1.0 and win.get("is_fraction"):
        u *= 100.0
    return max(0, min(100, int(round(100.0 - u))))


def _reset_epoch(win) -> float | None:
    if not isinstance(win, dict):
        return None
    val = win.get("resets_at")
    if val is None or isinstance(val, bool):
        return None
    if isinstance(val, (int, float)):
        v = float(val)
        return v / 1000.0 if v > 1e12 else v
    if isinstance(val, str) and val.strip():
        from datetime import datetime, timezone
        s = val.strip()
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        try:
            dt = datetime.fromisoformat(s)
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            return dt.timestamp()
        except ValueError:
            return None
    return None


def main() -> None:
    try:
        data = json.load(sys.stdin)
    except Exception:
        return
    if not isinstance(data, dict):
        return

    rl = data.get("rate_limits") or {}
    five = rl.get("five_hour") or {}
    week = rl.get("seven_day") or {}
    five_rem = _rem_pct(five)
    week_rem = _rem_pct(week)
    five_reset = _reset_epoch(five)
    week_reset = _reset_epoch(week)

    if five_rem is not None or week_rem is not None:
        rec = {
            "agent": "claude",
            "ts": time.time(),
            "five_h": five_rem,
            "five_h_reset_ts": five_reset,
            "weekly": week_rem,
            "weekly_reset_ts": week_reset,
        }
        spend = rl.get("spend_limit")
        if isinstance(spend, dict):
            rec["spend_limit"] = {
                k: spend.get(k) for k in ("used_usd", "limit_usd", "period") if k in spend
            }
        try:
            os.makedirs(os.path.dirname(USAGE_FILE), exist_ok=True)
            tmp = f"{USAGE_FILE}.{os.getpid()}.tmp"
            with open(tmp, "w") as f:
                json.dump(rec, f)
            os.replace(tmp, USAGE_FILE)
        except OSError:
            pass

    # Print a compact footer for Claude Code's own TUI
    parts = []
    model = data.get("model")
    if isinstance(model, dict):
        mname = str(model.get("display_name") or model.get("id") or "").strip()
        if mname:
            parts.append(mname)
    ctx = data.get("context_window")
    if isinstance(ctx, dict) and ctx.get("used_percentage") is not None:
        try:
            parts.append(f"ctx {int(round(float(ctx['used_percentage'])))}%")
        except (TypeError, ValueError):
            pass
    if five_rem is not None:
        parts.append(f"5h {five_rem}%")
    if week_rem is not None:
        parts.append(f"wk {week_rem}%")
    if parts:
        print(" · ".join(parts))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)
