#!/usr/bin/env python3
"""Agent Lights TUI + tmux bar client (stdlib only, no curses)."""

import argparse
import json
import os
import pathlib
import re
import select
import shutil
import signal
import subprocess
import sys
import termios
import time
import tty
import urllib.error
import urllib.request

DEFAULT_URL = "http://127.0.0.1:8777"
PILL = "tui-2026.12.17"
TOKEN_FILE = pathlib.Path(os.environ.get("AGENT_LIGHTS_TOKEN_FILE", "~/.config/agent-lights/token")).expanduser()
DS41_BIN = pathlib.Path("~/.local/bin/ds41-mode").expanduser()
TMUX_CONF = pathlib.Path("~/.tmux.conf").expanduser()
LIGHTS_BIN = pathlib.Path("~/.local/bin/lights").expanduser()
AGENT_LIGHTS_BIN = pathlib.Path("~/.local/bin/agent-lights-tui").expanduser()
BAR_BEGIN = "# >>> agent-lights-bar >>>"
BAR_END = "# <<< agent-lights-bar <<<"
ANSI_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
TMUX_STYLE_RE = re.compile(r"#\[[^\]]*\]")

LEVEL_RULES = {
    0: ("Cloud Direct", "Cloud direct (OFF)"),
    10: ("Minimal", "N>200L E>250L R>1200L"),
    20: ("Light", "N>120L E>150L R>800L"),
    30: ("Light-Mid", "N>80L E>100L R>600L"),
    40: ("Balanced-Light", "N>60L E>80L R>500L"),
    50: ("Balanced", "N>45L E>60L R>400L"),
    60: ("Standard", "N>30L E>40L R>300L"),
    70: ("Saver", "N>20L E>25L R>200L"),
    80: ("Heavy Saver", "N>10L E>15L R>150L"),
    90: ("Max Saver", "All New E>5L R>60L"),
}

COLORS = {"red": "\x1b[31m", "yellow": "\x1b[33m", "subagent": "\x1b[1;32m", "green": "\x1b[32m", "cyan": "\x1b[36m"}
RESET = "\x1b[0m"
BOLD = "\x1b[1m"
DIM = "\x1b[2m"
REV = "\x1b[7m"
BRIGHT_YELLOW = "\x1b[1;33m"
BRIGHT_GREEN = "\x1b[1;32m"
BRIGHT_RED = "\x1b[1;31m"
BRIGHT_CYAN = "\x1b[1;36m"

AGENT_CLIS = [
    ("agy", "Antigravity"),
    ("claude", "Claude Code"),
    ("hermes", "Hermes"),
    ("codex", "Codex"),
    ("grok", "Grok"),
    ("cursor-agent", "Cursor"),
]


def get_token():
    tok = os.environ.get("AGENT_LIGHTS_TOKEN", "").strip()
    if tok:
        return tok
    try:
        return TOKEN_FILE.read_text().strip()
    except OSError:
        return ""


def get_url():
    return os.environ.get("AGENT_LIGHTS_URL", DEFAULT_URL).rstrip("/")


def _headers(token):
    h = {"X-Agent-Lights-Pill": PILL, "Accept": "application/json"}
    if token:
        h["X-Agent-Lights-Token"] = token
    return h


def fetch_status(url, token, timeout=2.5):
    try:
        req = urllib.request.Request(url + "/status", headers=_headers(token))
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read().decode("utf-8", "replace")), None
    except urllib.error.HTTPError as e:
        return None, f"HTTP {e.code}"
    except Exception as e:
        return None, type(e).__name__


def _toggle_cmd():
    """Optional local fallback CLI for toggles (env var, else ds41-mode when configured)."""
    cmd = os.environ.get("AGENT_LIGHTS_TOGGLE_CMD", "").strip()
    if cmd:
        c = pathlib.Path(cmd).expanduser()
        if c.exists():
            return str(c)
    return None


def _toggle_fallback_bin(tid):
    """Local fallback binary for a toggle id, or None."""
    cmd = _toggle_cmd()
    if cmd:
        return cmd
    if tid == "ds41" and DS41_BIN.exists():
        return str(DS41_BIN)
    return None


def _resolve_toggle_id(url, token, tid=None):
    """Resolve the toggle id to use for a toggle action."""
    if tid:
        return str(tid)
    env = os.environ.get("AGENT_LIGHTS_TOGGLE_ID", "").strip()
    if env:
        return env
    data, err = fetch_status(url, token, timeout=2.0)
    toggles = (data.get("toggles") if isinstance(data, dict) else None) or []
    if toggles and isinstance(toggles[0], dict) and toggles[0].get("id"):
        return str(toggles[0]["id"])
    if DS41_BIN.exists():
        return "ds41"
    return ""


def send_toggle(url, token, action, tid=None, timeout=12.0):
    tid = _resolve_toggle_id(url, token, tid)
    if not tid:
        return None, "No toggle configured"
    body = json.dumps({"id": tid, "action": action}).encode()
    h = _headers(token)
    h["Content-Type"] = "application/json"
    try:
        req = urllib.request.Request(url + "/toggle", data=body, headers=h, method="POST")
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read().decode("utf-8", "replace")), None
    except Exception as e:
        err = type(e).__name__
    fb = _toggle_fallback_bin(tid)
    if fb:
        arg = f"set {action.split(':', 1)[1]}" if action.startswith("set:") else action
        try:
            p = subprocess.run([fb, *arg.split()], capture_output=True, text=True, timeout=timeout)
            out = p.stdout.strip()
            if out:
                return json.loads(out), None
            return None, (p.stderr.strip() or err)
        except Exception as e2:
            return None, type(e2).__name__
    return None, err


def send_close(url, token, sid, timeout=10.0):
    """POST /close with JSON {"id": sid}. Returns (dict|None, err|None)."""
    body = json.dumps({"id": sid}).encode()
    h = _headers(token)
    h["Content-Type"] = "application/json"
    try:
        req = urllib.request.Request(url + "/close", data=body, headers=h, method="POST")
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read().decode("utf-8", "replace")), None
    except urllib.error.HTTPError as e:
        return None, f"HTTP {e.code}"
    except Exception as e:
        return None, type(e).__name__


def parse_orch_detail(detail, toggle=None):
    """Parse the live /toggle or /status detail string into structured fields.

    Live detail looks like:
      "60% Standard - New >30L | Edit >40L | Read >300L | :8888 local-model (0/3 slots)"
    Returns dict with keys: on, level, name, rules, model, slots.
    """
    toggle = toggle or {}
    on = bool(toggle.get("on", True))
    try:
        level = int(toggle.get("level", 0) or 0)
    except Exception:
        level = 0
    if not on:
        level = 0
    is_ds41 = (str(toggle.get("id") or "") == "ds41") or ("New >" in (detail or ""))
    name, rules = LEVEL_RULES.get(level, ("", "")) if is_ds41 else ("", "")
    model, slots = "", ""
    if detail:
        m = re.search(r":\d+\s+([^\s(]+)", detail)
        if m:
            model = m.group(1)
        m = re.search(r"\((\d+/\d+)\s+slots?\)", detail)
        if m:
            slots = m.group(1)
    return {"on": on, "level": level, "name": name, "rules": rules, "model": model, "slots": slots}


def parse_detail(detail):
    name, rules, model, slots = "", "", "", ""
    if not detail:
        return name, rules, model, slots
    m = re.search(r"(\d+)%\s*([^|]+?)\s*\|", detail)
    if m:
        name = m.group(2).strip()
    m = re.search(r"\|\s*([^|]+?)\s*\|", detail)
    if m:
        rules = m.group(1).strip()
    m = re.search(r":\d+\s+(\S+)", detail)
    if m:
        model = m.group(1)
    m = re.search(r"\((\d+/\d+)\s*slots?\)", detail)
    if m:
        slots = m.group(1)
    return name, rules, model, slots


def fmt_age(sec):
    try:
        sec = int(sec)
    except Exception:
        return "?"
    if sec < 60:
        return f"{sec}s"
    if sec < 3600:
        return f"{sec // 60}m"
    return f"{sec // 3600}h"


def fmt_quota_reset(rst):
    """Compact '4h 38m' -> '4h38m'."""
    if not rst:
        return ""
    s = str(rst).strip()
    s = re.sub(r"\s+", "", s)
    return s


def parse_rows(data):
    """Parse data['rows'] (newline-separated string OR list[str]) into row dicts.

    Each line is tab-separated: tag, color, window, sid, label, desc.
    Cross-references data['sessions'] by id (fallback label) to fill
    agent/state/age_s; falls back to parsing state/age from desc.
    """
    if not data:
        return []
    raw = data.get("rows")
    if isinstance(raw, str):
        lines = raw.splitlines()
    elif isinstance(raw, list):
        lines = []
        for r in raw:
            if isinstance(r, str):
                lines.append(r)
            elif isinstance(r, (list, tuple)):
                lines.append("\t".join(str(x) for x in r))
    else:
        lines = []
    sessions = data.get("sessions") or []
    by_id = {}
    by_label = {}
    for s in sessions:
        if not isinstance(s, dict):
            continue
        sid = s.get("id")
        if sid:
            by_id[sid] = s
        lbl = s.get("label")
        if lbl:
            by_label[lbl] = s
    rows = []
    for line in lines:
        if not line.strip():
            continue
        parts = line.split("\t")
        parts += [""] * (6 - len(parts))
        tag, color, window, sid, label, desc = parts[:6]
        s = by_id.get(sid) or by_label.get(label) or {}
        agent = s.get("agent", "")
        state = s.get("state", "")
        age_s = s.get("age_s", 0)
        if not state or not age_s:
            m = re.search(r"-\s*([A-Za-z_]+)\s+(\d+)\s*([smhd])\b", desc or "")
            if m:
                if not state:
                    state = m.group(1)
                if not age_s:
                    n = int(m.group(2))
                    unit = m.group(3)
                    age_s = n * {"s": 1, "m": 60, "h": 3600, "d": 86400}.get(unit, 1)
        if color == "subagent":
            m = re.search(r"(\d+)\s*subagents?[^\t|]*", desc or "")
            if m:
                state = m.group(0).strip()
            elif not state or state.lower() in ("done", "idle", "green", "ready"):
                state = "subagent"
        rows.append({"tag": tag, "color": color, "window": window, "sid": sid, "label": label,
                     "desc": desc, "agent": agent, "state": state, "age_s": age_s})
    order = {"red": 0, "yellow": 1, "subagent": 2, "green": 3, "off": 4}
    rows.sort(key=lambda r: (order.get(r["color"], 3), r["age_s"] if isinstance(r["age_s"], (int, float)) else 1e9))
    return rows


def parse_closed(data):
    """Parse data['closed'] (newline-separated TSV: tag\\tsid\\tdesc) into dicts."""
    if not data:
        return []
    raw = data.get("closed")
    if isinstance(raw, str):
        lines = raw.splitlines()
    elif isinstance(raw, list):
        lines = []
        for r in raw:
            if isinstance(r, str):
                lines.append(r)
            elif isinstance(r, (list, tuple)):
                lines.append("\t".join(str(x) for x in r))
    else:
        lines = []
    out = []
    for line in lines:
        if not line.strip():
            continue
        parts = line.split("\t")
        parts += [""] * (3 - len(parts))
        tag, sid, desc = parts[:3]
        agent = sid.partition("-")[0] if sid else ""
        rest = sid.split("-", 1)[1] if "-" in sid else sid
        short = rest[:4] if rest else ""
        label = f"{tag}-{short}" if short else tag
        age = ""
        m = re.search(r"closed\s+(\d+\s*[smhd])\s*ago", desc or "")
        if m:
            age = m.group(1).replace(" ", "")
        out.append({"tag": tag, "sid": sid, "label": label, "agent": agent,
                    "desc": desc, "age": age, "closed": True})
    return out


def parse_status(data):
    out = {"on": False, "ready": False, "health": "ok", "level": 0, "name": "", "rules": "",
           "model": "", "spec": "", "slots": "", "agents": [], "usage": "", "raw": data,
           "has_toggle": False, "toggle_id": "", "toggle_label": "",
           "toggle_full_label": "", "has_level": False}
    toggles = data.get("toggles") or []
    want = os.environ.get("AGENT_LIGHTS_TOGGLE_ID", "").strip()
    if want:
        t = next((x for x in toggles if str(x.get("id") or "") == want), None)
    else:
        t = next((x for x in toggles if x.get("id") == "ds41"), toggles[0] if toggles else None)
    if t:
        out["has_toggle"] = True
        out["toggle_id"] = str(t.get("id") or "")
        raw_lbl = str(t.get("label") or t.get("name") or out["toggle_id"] or "Toggle").strip()
        out["toggle_full_label"] = raw_lbl
        out["toggle_label"] = "Orch" if raw_lbl.lower() in ("cloud orch", "cloud orchestrator") else raw_lbl[:10]
        out["has_level"] = (t.get("level") is not None)
        out["on"] = bool(t.get("on"))
        out["ready"] = bool(t.get("ready"))
        raw_h = str(t.get("health") or "").strip().lower()
        if raw_h in ("ok", "partial", "down"):
            out["health"] = raw_h
        elif not out["ready"] and out["on"]:
            out["health"] = "down"
        else:
            out["health"] = "ok"
        lvl = t.get("level") or 0
        try:
            lvl = int(lvl)
        except Exception:
            lvl = 0
        out["level"] = lvl if out["on"] else 0
        parsed = parse_orch_detail(t.get("detail", ""), t)
        out["toggle_detail"] = str(t.get("detail") or "").strip()
        out["name"] = parsed["name"]
        out["rules"] = parsed["rules"]
        out["model"] = str(t.get("model") or "").strip() or parsed["model"]
        out["spec"] = str(t.get("spec") or "").strip()
        out["slots"] = parsed["slots"]
    out["agents"] = parse_rows(data)
    usage = data.get("usage") or []
    if usage and isinstance(usage[0], dict):
        u = usage[0]
        fh = u.get("five_h")
        wk = u.get("weekly")
        rst = u.get("five_h_reset")
        if fh is not None:
            s = f"Quota: 5h {fh}%"
            if rst:
                s += f"({fmt_quota_reset(rst)})"
            if wk is not None:
                s += f" wk {wk}%"
            out["usage"] = s
    return out


def vis_len(s):
    return len(ANSI_RE.sub("", s))


def clip_ansi(s, max_w):
    if vis_len(s) <= max_w:
        return s
    out, vis, i = [], 0, 0
    while i < len(s) and vis < max_w:
        m = ANSI_RE.match(s, i)
        if m:
            out.append(m.group(0))
            i = m.end()
            continue
        out.append(s[i])
        vis += 1
        i += 1
    out.append(RESET)
    return "".join(out)


def _dot(color, on=True):
    if color == "subagent":
        return f"{BRIGHT_GREEN}●{BRIGHT_YELLOW}•{RESET}"
    c = COLORS.get(color, "")
    return f"{c}{'●' if on else '○'}{RESET}"


def _bright_dot(color):
    if color == "subagent":
        return f"{BRIGHT_GREEN}●{BRIGHT_YELLOW}•{RESET}"
    if color == "yellow":
        return f"{BRIGHT_YELLOW}●{RESET}"
    if color == "green":
        return f"{BRIGHT_GREEN}●{RESET}"
    if color == "red":
        return f"{BRIGHT_RED}●{RESET}"
    return f"{BRIGHT_GREEN}●{RESET}"


def _pill_bar(p, width):
    """Build the hero lights bar line (line 2): dots + labels + right badge."""
    agents = p["agents"] if p else []
    active = [a for a in agents if a["color"] in ("red", "yellow", "subagent", "green")]
    if p and p.get("has_toggle"):
        h = p.get("health", "ok")
        if p["on"] and h == "down":
            badge = f"{BRIGHT_RED}{BOLD}│ ●{p['toggle_label']}:DOWN{RESET}"
        elif p["on"] and h == "partial":
            badge = f"{BRIGHT_RED}{BOLD}│ ●{p['toggle_label']}:PARTIAL{RESET}"
        elif p["on"]:
            val = f"{p['level']}%" if p.get("has_level") else "ON"
            badge = f"│ {p['toggle_label']}:{val}"
        else:
            badge = f"{BRIGHT_RED}│ {p['toggle_label']}:OFF{RESET}"
    else:
        badge = ""
    badge_w = vis_len(badge)
    left_room = max(4, width - badge_w - 1)
    if not active:
        left = f"{DIM}○ idle{RESET}"
    else:
        parts = []
        used = 0
        shown = 0
        for a in active:
            lbl = a["label"] or a["tag"]
            seg = f"{_bright_dot(a['color'])}{lbl}"
            seg_w = vis_len(seg) + 1
            if used + seg_w > left_room:
                break
            parts.append(seg)
            used += seg_w
            shown += 1
        extra = len(active) - shown
        if extra > 0:
            parts.append(f"{DIM}+{extra}{RESET}")
        left = " ".join(parts) if parts else f"{DIM}○ idle{RESET}"
    pad = max(1, width - vis_len(left) - badge_w)
    return left + " " * pad + badge


def render_screen(data, width, height, err=None, toast=None, plain=False, stats_lines=None,
                  changed_notice=False, sel_idx=0, scroll_top=0, view="active",
                  confirm_close=None, new_menu=None):
    width = max(32, min(width, 72))
    height = max(8, height)
    lines = []
    p = parse_status(data) if data else None
    now = time.strftime("%H:%M:%S")
    # Line 1: header
    hdr = f"{BOLD}AGENT LIGHTS{RESET}"
    pad = max(1, width - vis_len(hdr) - len(now))
    lines.append(hdr + " " * pad + now)
    # Line 2: hero lights bar (ALWAYS visible)
    lines.append(_pill_bar(p, width))
    # Line 3: divider
    lines.append("─" * width)
    # Lines 4-6: compact cloud orch + quota (max 3 lines)
    if err or not p:
        lines.append(f"{COLORS['red']}Lights: {err or 'no data'}{RESET}")
        lines.append("")
        lines.append("")
    else:
        if p.get("has_toggle"):
            lbl = p["toggle_label"]
            h = p.get("health", "ok")
            ms = " · ".join(x for x in (p.get("model"), p.get("spec")) if x)
            if not p.get("has_level"):
                if p["on"] and h in ("down", "partial"):
                    tag = "LOCAL AI DOWN" if h == "down" else "LOCAL AI PARTIAL"
                    lines.append(f"{BRIGHT_RED}{BOLD}● {lbl}: {tag}{RESET}")
                    lines.append(f"{BRIGHT_RED}{p.get('toggle_detail') or tag}{RESET}")
                else:
                    lines.append(f"{lbl}: {'ON' if p['on'] else 'OFF'}" + (f"  {ms}" if ms else ""))
                    lines.append(p.get("toggle_detail") or "")
            elif p["on"]:
                filled = max(0, min(10, round(p["level"] / 10)))
                bar = "█" * filled + "░" * (10 - filled)
                slots = f" {p['slots']}" if p.get("slots") else ""
                if h in ("down", "partial"):
                    tag = "AI DOWN!" if h == "down" else "AI PARTIAL!"
                    lines.append(f"{BRIGHT_RED}{BOLD}● {lbl}: {p['level']}% {tag}{RESET}")
                    lines.append(f"{BRIGHT_RED}{p.get('toggle_detail') or tag}{RESET}")
                else:
                    name_part = f" {p['name']}" if p.get("name") else ""
                    lines.append(f"{lbl}: {p['level']}%{name_part}  [{bar}]{slots}")
                    meta = " │ ".join(x for x in (ms or p.get("model"), p.get("rules")) if x)
                    if not meta and p.get("toggle_detail"):
                        meta = p["toggle_detail"]
                    lines.append(meta)
            else:
                lines.append(f"{lbl}: OFF  [░░░░░░░░░░]" + (f"  {BRIGHT_RED}(AI {h.upper()}){RESET}" if h in ("down", "partial") else ""))
                off_note = ms or ("Cloud direct (OFF)" if p.get("toggle_id") == "ds41" else (p.get("toggle_detail") or "OFF"))
                lines.append(off_note)
        else:
            lines.append("")
            lines.append("")
        if p["usage"]:
            lines.append(p["usage"])
    # Line 7: divider
    lines.append("─" * width)
    # Reserve bottom 3 lines (toast/notice + 2-line footer)
    avail = height - len(lines) - 3
    closed = parse_closed(data) if data else []
    active = [a for a in (p["agents"] if p else []) if a["color"] in ("red", "yellow", "subagent", "green")]
    if stats_lines is not None:
        if avail > 0:
            lines.append(f"{DIM}[any key -> back]{RESET}")
            for sl in stats_lines[: max(0, avail - 1)]:
                lines.append(sl)
    elif new_menu is not None:
        if avail > 0:
            lines.append(f"{BOLD}New Session (in tmux):{RESET}")
            for i, (exe, name) in enumerate(new_menu, 1):
                lines.append(f"  [{i}] {name} ({exe})")
                if exe == "agy" and p and p.get("has_toggle") and p.get("has_level") and p.get("on"):
                    lines.append(f"      {DIM}(uses current {p['level']}% {p['toggle_label']}){RESET}")
            lines.append(f"  {DIM}[Esc/q] Cancel{RESET}")
    elif avail > 0:
        if view == "closed":
            items = closed
            sel_tag = f"{min(sel_idx + 1, len(items))}/{len(items)}" if items else "0"
            hdr_s = f"Closed {sel_tag}  [c:Active {len(active)}]"
        else:
            items = active
            sel_tag = f"{min(sel_idx + 1, len(items))}/{len(items)}" if items else "0"
            hdr_s = f"Active {sel_tag}  [c:Closed {len(closed)}]"
        lines.append(hdr_s)
        room = avail - 1
        if room > 0:
            if not items:
                lines.append(f"{DIM}○ {'No closed sessions' if view == 'closed' else 'All agents idle'}{RESET}")
            else:
                sel_idx = max(0, min(sel_idx, len(items) - 1))
                if sel_idx < scroll_top:
                    scroll_top = sel_idx
                if sel_idx >= scroll_top + room:
                    scroll_top = sel_idx - room + 1
                scroll_top = max(0, min(scroll_top, max(0, len(items) - room)))
                show = items[scroll_top:scroll_top + room]
                for i, a in enumerate(show):
                    idx = scroll_top + i
                    is_sel = (idx == sel_idx)
                    ptr = f"{BRIGHT_CYAN}▸{RESET} " if is_sel else "  "
                    if view == "closed":
                        lbl = a["label"]
                        desc = a["desc"] or ""
                        body = f"{lbl} {desc}"
                        row = f"{ptr}{DIM}○{RESET} {BOLD}{body}{RESET}" if is_sel else f"{ptr}{DIM}○{RESET} {body}"
                    else:
                        lbl = a["label"] or a["tag"]
                        body = f"{lbl} {a['state'] or 'idle'} {fmt_age(a['age_s'])} {a['agent']}"
                        row = f"{ptr}{_dot(a['color'])} {BOLD}{body}{RESET}" if is_sel else f"{ptr}{_dot(a['color'])} {body}"
                    lines.append(row)
    # Toast / confirm / notice line
    if confirm_close:
        lbl = confirm_close.get("label") or confirm_close.get("tag") or "?"
        ag = confirm_close.get("agent") or ""
        lines.append(f"{BRIGHT_RED}Close {lbl} ({ag})? [y/N]{RESET}")
    elif toast:
        lines.append(toast)
    elif changed_notice and p and p.get("toggle_id") == "ds41" and p.get("has_level"):
        lines.append(f"Next agy session uses new {p['level']}%")
    else:
        lines.append("")
    # 2-line footer ALWAYS reserved
    if p and p.get("has_toggle") and p.get("has_level"):
        lines.append(f"↑↓:Pick ↵:Open x:Close n:New ←→:{p['toggle_label']}%")
        has_stats = (p.get("toggle_id") == "ds41") or bool(os.environ.get("AGENT_LIGHTS_TOGGLE_CMD", "").strip())
        lines.append("1-9:Set% 0:Off c:Closed s:Stats q:Quit" if has_stats else "1-9:Set% 0:Off c:Closed q:Quit")
    elif p and p.get("has_toggle"):
        lines.append(f"↑↓:Pick ↵:Open x:Close n:New o:{p['toggle_label']}")
        lines.append("c:Closed q:Quit")
    else:
        lines.append("↑↓:Pick ↵:Open x:Close n:New")
        lines.append("c:Closed q:Quit")
    out = []
    for ln in lines[:height]:
        ln = clip_ansi(ln, width)
        if plain:
            ln = ANSI_RE.sub("", ln)
        out.append(ln)
    return "\n".join(out)


def render_bar(data, plain=False):
    """Render the tmux status-right bar string from /status data."""
    if not data:
        s = "Lights:#[fg=red]down#[default]"
        return TMUX_STYLE_RE.sub("", s) if plain else s
    p = parse_status(data)
    rows = parse_rows(data)
    dots = []
    for a in rows[:6]:
        if a["color"] == "subagent":
            dots.append("#[fg=green]●#[fg=yellow]•")
            continue
        c = a["color"] if a["color"] in COLORS else "green"
        dots.append(f"#[fg={c}]●")
    extra = len(rows) - 6
    if extra > 0:
        dots.append(f"#[default]+{extra}")
    dot_s = "".join(dots) or "#[fg=green]●"
    if p.get("has_toggle"):
        h = p.get("health", "ok")
        if p["on"] and h == "down":
            tog = f"{p['toggle_label']}:#[fg=red,bold,blink]AI-DOWN#[default]"
        elif p["on"] and h == "partial":
            tog = f"{p['toggle_label']}:#[fg=red,bold,blink]PARTIAL#[default]"
        elif p["on"]:
            val = f"{p['level']}%" if p.get("has_level") else "ON"
            mtag = f" {p['model']}" if p.get("model") else ""
            slots = f" {p['slots']}" if p.get("slots") else ""
            tog = f"{p['toggle_label']}:#[fg=cyan]{val}#[default]{mtag}{slots}"
        else:
            tog = f"{p['toggle_label']}:#[fg=red]OFF#[default]"
        s = f"{dot_s}#[default] {tog}"
    else:
        s = f"{dot_s}#[default]"
    if plain:
        s = TMUX_STYLE_RE.sub("", s)
        s = ANSI_RE.sub("", s)
    return s


def bar_string(url, token, plain=False):
    data, err = fetch_status(url, token, timeout=1.5)
    if err or not data:
        s = "Lights:#[fg=red]down#[default]"
        return TMUX_STYLE_RE.sub("", s) if plain else s
    return render_bar(data, plain=plain)


def _bar_command():
    """Return the CLI path tmux should invoke for --bar."""
    try:
        me = os.path.realpath(__file__)
    except Exception:
        me = __file__
    for cand in (LIGHTS_BIN, AGENT_LIGHTS_BIN):
        try:
            if cand.exists() and os.path.realpath(str(cand)) == me:
                return str(cand)
        except OSError:
            pass
    return me


def tmux_block():
    cmd = _bar_command()
    cmd_expr = f'"{cmd}"' if " " in cmd else cmd
    return (f"{BAR_BEGIN}\n"
            "set -g status-interval 5\n"
            "set -g status-right-length 45\n"
            f"set -g status-right '#({cmd_expr} --bar)'\n"
            f"{BAR_END}\n")


def tmux_apply(enable):
    try:
        text = TMUX_CONF.read_text() if TMUX_CONF.exists() else ""
    except OSError:
        text = ""
    had_block = BAR_BEGIN in text
    backup_path = str(TMUX_CONF) + ".bak-lights"
    made_backup = False
    if enable and not pathlib.Path(backup_path).exists() and TMUX_CONF.exists():
        try:
            shutil.copy2(TMUX_CONF, backup_path)
            made_backup = True
        except OSError:
            pass
    lines = text.splitlines(keepends=True)
    out, skip = [], False
    for ln in lines:
        if ln.strip() == BAR_BEGIN:
            skip = True
            continue
        if ln.strip() == BAR_END:
            skip = False
            continue
        if not skip:
            out.append(ln)
    new = "".join(out).rstrip("\n")
    if enable:
        new = (new + "\n" if new else "") + tmux_block()
    else:
        new = new + "\n" if new else ""
    try:
        TMUX_CONF.write_text(new)
    except OSError as e:
        print(f"tmux conf error: {e}", file=sys.stderr)
        return 1
    reloaded = False
    if shutil.which("tmux") and os.environ.get("TMUX"):
        try:
            subprocess.run(["tmux", "source-file", str(TMUX_CONF)], capture_output=True)
            reloaded = True
        except Exception:
            reloaded = False
    if enable:
        if reloaded:
            live = "live tmux reloaded"
        elif shutil.which("tmux") and os.environ.get("TMUX"):
            live = "reload failed"
        else:
            live = "start tmux to see bar"
        if made_backup:
            print(f"tmux bar enabled in ~/.tmux.conf (backup: ~/.tmux.conf.bak-lights; {live})")
        else:
            print(f"tmux bar enabled in ~/.tmux.conf ({live})")
    else:
        if not had_block:
            print("tmux bar removed from ~/.tmux.conf (already absent)")
        elif reloaded:
            print("tmux bar removed from ~/.tmux.conf (live tmux reloaded)")
        elif shutil.which("tmux") and os.environ.get("TMUX"):
            print("tmux bar removed from ~/.tmux.conf (reload failed)")
        else:
            print("tmux bar removed from ~/.tmux.conf (start tmux to see change)")
    return 0


def detect_agent_clis():
    """Return list of (exe, name) for installed agent CLIs."""
    extra_dirs = [pathlib.Path("~/.local/bin").expanduser(), pathlib.Path("~/.grok/bin").expanduser()]
    found = []
    for exe, name in AGENT_CLIS:
        if shutil.which(exe):
            found.append((exe, name))
            continue
        for d in extra_dirs:
            cand = d / exe
            if cand.exists() and os.access(str(cand), os.X_OK):
                found.append((exe, name))
                break
    return found


def find_open_bin():
    w = shutil.which("agent-lights-open")
    if w:
        return w
    cand = pathlib.Path("~/.local/bin/agent-lights-open").expanduser()
    if cand.exists():
        return str(cand)
    sib = pathlib.Path(__file__).with_name("agent-lights-open")
    if sib.exists():
        return str(sib)
    return None


def _suspend_tui(fd, old_tty):
    try:
        termios.tcsetattr(fd, termios.TCSADRAIN, old_tty)
    except Exception:
        pass
    try:
        os.write(1, b"\x1b[?25h\x1b[?1049l")
    except OSError:
        pass
    try:
        signal.signal(signal.SIGINT, signal.SIG_IGN)
    except Exception:
        pass
    try:
        signal.signal(signal.SIGWINCH, signal.SIG_DFL)
    except Exception:
        pass
    try:
        sys.stdout.write("\x1b[2J\x1b[H")
        sys.stdout.flush()
    except Exception:
        pass


def _resume_tui(fd, old_tty=None):
    if old_tty is not None:
        try:
            termios.tcsetattr(fd, termios.TCSADRAIN, old_tty)
        except Exception:
            pass
    try:
        tty.setcbreak(fd)
    except Exception:
        pass
    try:
        sys.stdout.write("\x1b[?1049h\x1b[?25l")
        sys.stdout.flush()
    except Exception:
        pass


def _run_child(cmd, env=None):
    """Run a child process with default SIGINT so Ctrl-C goes to the child."""
    try:
        return subprocess.run(cmd, env=env,
                              preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
    except Exception as e:
        print(f"error: {e}")
        return None


def _wait_enter():
    try:
        sys.stdout.write("Press Enter to return to lights...")
        sys.stdout.flush()
        sys.stdin.readline()
    except Exception:
        pass


def _resume_cmd_for(agent):
    """Return a resume command list for a closed session's agent, or None."""
    a = (agent or "").lower()
    if a in ("antigravity", "agy"):
        return ["agy", "--resume"]
    if a == "hermes":
        return ["hermes", "--resume"]
    if a == "grok":
        return ["grok", "--resume"]
    if a == "claude":
        return ["claude", "--resume"]
    if a == "codex":
        return ["codex", "resume"]
    return None


def _tmux_err_line(p):
    try:
        err = (p.stderr or b"")
        if isinstance(err, bytes):
            err = err.decode("utf-8", "replace")
        err = err.strip()
        if err:
            return err.splitlines()[0][:48]
    except Exception:
        pass
    return ""


def run_tui(args):
    url, token = get_url(), get_token()
    width = args.width or shutil.get_terminal_size((40, 20)).columns
    height = shutil.get_terminal_size((40, 20)).lines
    data, err = fetch_status(url, token)
    toast, toast_until = None, 0.0
    stats_lines, changed = None, False
    sel_idx, scroll_top = 0, 0
    view = "active"
    confirm_close = None
    new_menu = None
    last_poll = time.time()
    fd = sys.stdin.fileno()
    old_tty = termios.tcgetattr(fd)
    stop = {"v": False}

    def on_sig(*_):
        stop["v"] = True

    def on_winch(*_):
        pass

    def install_signals():
        try:
            signal.signal(signal.SIGWINCH, on_winch)
        except Exception:
            pass
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            try:
                signal.signal(sig, on_sig)
            except Exception:
                pass

    install_signals()

    def current_items():
        if view == "closed":
            return parse_closed(data)
        p = parse_status(data) if data else None
        return [a for a in (p["agents"] if p else []) if a["color"] in ("red", "yellow", "subagent", "green")]

    def clamp_sel():
        nonlocal sel_idx, scroll_top
        items = current_items()
        if not items:
            sel_idx, scroll_top = 0, 0
            return
        sel_idx = max(0, min(sel_idx, len(items) - 1))

    def read_key():
        """Read one key, parsing ANSI escape sequences. Returns str or None."""
        try:
            raw_b = os.read(fd, 1)
        except InterruptedError:
            return None
        except OSError:
            return "EOF"
        if raw_b == b"":
            return "EOF"
        if raw_b == b"\x1b":
            seq = b""
            known = (b"[A", b"[B", b"[C", b"[D", b"OA", b"OB", b"OC", b"OD", b"[3~")
            for i in range(8):
                wait = 0.12 if i == 0 else 0.04
                try:
                    r2, _, _ = select.select([fd], [], [], wait)
                except InterruptedError:
                    break
                except OSError:
                    break
                if not r2:
                    break
                try:
                    b2 = os.read(fd, 1)
                except InterruptedError:
                    break
                except OSError:
                    break
                if b2 == b"":
                    break
                seq += b2
                if seq in known:
                    break
                if len(seq) >= 2 and seq[0:1] == b"[" and 0x40 <= seq[-1] <= 0x7e:
                    break
            if seq in (b"[A", b"OA"):
                return "UP"
            if seq in (b"[B", b"OB"):
                return "DOWN"
            if seq in (b"[C", b"OC"):
                return "RIGHT"
            if seq in (b"[D", b"OD"):
                return "LEFT"
            if seq == b"[3~":
                return "DELETE"
            if seq == b"":
                return "ESC"
            return None
        ch = raw_b.decode("utf-8", "replace")
        if ch in ("\r", "\n"):
            return "ENTER"
        if ch in ("\x7f", "\x08"):
            return "BACKSPACE"
        if ch == "k":
            return "UP"
        if ch == "j":
            return "DOWN"
        return ch

    def open_selected():
        nonlocal toast, toast_until, data, err, last_poll
        items = current_items()
        if not items:
            return
        sel_idx_c = max(0, min(sel_idx, len(items) - 1))
        sess = items[sel_idx_c]
        sid = sess.get("sid") or sess.get("id") or ""
        is_closed = bool(sess.get("closed"))
        # Find live session record for tmux target
        live_sess = None
        for s in (data.get("sessions") or []) if data else []:
            if isinstance(s, dict) and (s.get("id") == sid or s.get("label") == sess.get("label")):
                live_sess = s
                break
        tmux_target = (live_sess or {}).get("tmux") if live_sess else None
        in_tmux = bool(os.environ.get("TMUX"))
        _suspend_tui(fd, old_tty)
        try:
            if in_tmux and tmux_target:
                p = _run_child(["tmux", "switch-client", "-t", tmux_target])
                if p is not None and p.returncode != 0:
                    el = _tmux_err_line(p)
                    toast = f"tmux switch failed ({p.returncode})" + (f": {el}" if el else "")
                    toast_until = time.time() + 4
            elif not in_tmux:
                open_bin = find_open_bin()
                if open_bin:
                    p = _run_child([open_bin, sid])
                    if p is not None and p.returncode != 0:
                        _wait_enter()
                else:
                    print(f"No agent-lights-open found for {sid}")
                    _wait_enter()
            else:
                # Inside tmux, no live tmux target
                if is_closed:
                    rc = _resume_cmd_for(sess.get("agent"))
                    if rc and shutil.which("tmux"):
                        cli = re.sub(r"[^A-Za-z0-9_-]", "-", sess.get("agent") or "agent")
                        name = f"{cli}-{time.strftime('%m%d-%H%M%S')}"
                        exe = rc[0]
                        if shutil.which(exe):
                            np = subprocess.run(["tmux", "new-session", "-d", "-s", name, "-c", os.path.expanduser("~"), *rc],
                                                capture_output=True)
                            if np.returncode != 0:
                                el = _tmux_err_line(np)
                                toast = f"tmux new failed ({np.returncode})" + (f": {el}" if el else "")
                                toast_until = time.time() + 4
                            else:
                                p = _run_child(["tmux", "switch-client", "-t", f"={name}"])
                                if p is not None and p.returncode != 0:
                                    el = _tmux_err_line(p)
                                    toast = f"tmux switch failed ({p.returncode})" + (f": {el}" if el else "")
                                    toast_until = time.time() + 4
                        else:
                            print(f"{exe} not installed")
                            _wait_enter()
                    else:
                        print("Detach tmux (Ctrl-B d) or run outside tmux to move plain tabs")
                        _wait_enter()
                else:
                    print("Detach tmux (Ctrl-B d) or run outside tmux to move plain tabs")
                    _wait_enter()
        finally:
            _resume_tui(fd, old_tty)
            install_signals()
            data, err = fetch_status(url, token)
            last_poll = time.time()

    def start_new(exe):
        nonlocal toast, toast_until, data, err, last_poll
        _suspend_tui(fd, old_tty)
        try:
            exe_path = shutil.which(exe)
            if not exe_path:
                for d in (pathlib.Path("~/.local/bin").expanduser(), pathlib.Path("~/.grok/bin").expanduser()):
                    cand = d / exe
                    if cand.exists() and os.access(str(cand), os.X_OK):
                        exe_path = str(cand)
                        break
            if not exe_path:
                print(f"{exe} not installed")
                _wait_enter()
                return
            cli = re.sub(r"[^A-Za-z0-9_-]", "-", exe)
            name = f"{cli}-{time.strftime('%m%d-%H%M%S')}"
            home = os.path.expanduser("~")
            if shutil.which("tmux"):
                if os.environ.get("TMUX"):
                    np = subprocess.run(["tmux", "new-session", "-d", "-s", name, "-c", home, exe_path],
                                        capture_output=True)
                    if np.returncode != 0:
                        el = _tmux_err_line(np)
                        toast = f"tmux new failed ({np.returncode})" + (f": {el}" if el else "")
                        toast_until = time.time() + 4
                    else:
                        p = _run_child(["tmux", "switch-client", "-t", f"={name}"])
                        if p is not None and p.returncode != 0:
                            el = _tmux_err_line(p)
                            toast = f"tmux switch failed ({p.returncode})" + (f": {el}" if el else "")
                            toast_until = time.time() + 4
                else:
                    _run_child(["tmux", "new-session", "-s", name, "-c", home, exe_path])
            else:
                _run_child([exe_path])
        finally:
            _resume_tui(fd, old_tty)
            install_signals()
            data, err = fetch_status(url, token)
            last_poll = time.time()

    try:
        sys.stdout.write("\x1b[?1049h\x1b[?25l")
        sys.stdout.flush()
        tty.setcbreak(fd)
        while not stop["v"]:
            if time.time() - last_poll >= args.interval:
                data, err = fetch_status(url, token)
                last_poll = time.time()
            if toast and time.time() > toast_until:
                toast = None
            clamp_sel()
            sz = shutil.get_terminal_size((width, height))
            width, height = (args.width or sz.columns), sz.lines
            screen = render_screen(data, width, height, err=err, toast=toast,
                                   stats_lines=stats_lines, changed_notice=changed,
                                   sel_idx=sel_idx, scroll_top=scroll_top, view=view,
                                   confirm_close=confirm_close, new_menu=new_menu)
            sys.stdout.write("\x1b[H\x1b[2J" + screen)
            sys.stdout.flush()
            try:
                r, _, _ = select.select([fd], [], [], 0.5)
            except InterruptedError:
                continue
            except OSError:
                break
            if not r:
                continue
            key = read_key()
            if key is None:
                continue
            if key == "EOF":
                break
            # Confirm close state
            if confirm_close is not None:
                if key in ("y", "Y"):
                    sid = confirm_close.get("sid") or confirm_close.get("id") or ""
                    lbl = confirm_close.get("label") or confirm_close.get("tag") or "?"
                    if not isinstance(sid, str) or not sid.strip():
                        toast = "Cannot close: missing session id"
                        toast_until = time.time() + 4
                        confirm_close = None
                        continue
                    res, e = send_close(url, token, sid)
                    if res:
                        msg = res.get("message") or res.get("result") or "SIGTERM"
                        toast = f"Closed {lbl} ({msg})"
                    else:
                        toast = f"Close {lbl} failed: {e or 'fail'}"
                    toast_until = time.time() + 4
                    confirm_close = None
                    data, err = fetch_status(url, token)
                    last_poll = time.time()
                else:
                    confirm_close = None
                    toast = "Cancelled"
                    toast_until = time.time() + 2
                continue
            # New session menu
            if new_menu is not None:
                if key in ("ESC", "q", "Q"):
                    new_menu = None
                    continue
                if key.isdigit():
                    idx = int(key) - 1
                    if 0 <= idx < len(new_menu):
                        exe = new_menu[idx][0]
                        new_menu = None
                        start_new(exe)
                        continue
                continue
            if key in ("q", "Q", "\x03"):
                break
            if stats_lines is not None:
                stats_lines = None
                continue
            if key == "UP":
                sel_idx = max(0, sel_idx - 1)
                continue
            if key == "DOWN":
                items = current_items()
                if items:
                    sel_idx = min(len(items) - 1, sel_idx + 1)
                continue
            if key == "LEFT":
                action = "down"
            elif key == "RIGHT":
                action = "up"
            elif key == "ENTER":
                open_selected()
                continue
            elif key in ("x", "X", "DELETE", "BACKSPACE"):
                items = current_items()
                if not items:
                    continue
                sel_idx_c = max(0, min(sel_idx, len(items) - 1))
                sess = items[sel_idx_c]
                if sess.get("closed"):
                    toast = "Already closed (Enter to reopen)"
                    toast_until = time.time() + 3
                else:
                    confirm_close = sess
                continue
            elif key in ("c", "C"):
                view = "closed" if view == "active" else "active"
                sel_idx, scroll_top = 0, 0
                continue
            elif key in ("n", "N"):
                clis = detect_agent_clis()
                if clis:
                    new_menu = clis
                else:
                    toast = "No agent CLIs found"
                    toast_until = time.time() + 3
                continue
            elif key in ("+", "="):
                action = "up"
            elif key in ("-", "_"):
                action = "down"
            elif key in "123456789":
                action = f"set:{int(key) * 10}"
            elif key in ("0", "o", "O"):
                action = "toggle"
            elif key in ("d", "D"):
                action = "standard"
            elif key in ("s", "S"):
                fb = _toggle_cmd() or (str(DS41_BIN) if DS41_BIN.exists() else None)
                if not fb:
                    toast = "No local toggle stats script configured"
                    toast_until = time.time() + 3
                    continue
                try:
                    p = subprocess.run([fb, "stats", "today"], capture_output=True, text=True, timeout=8)
                    stats_lines = (p.stdout or p.stderr or "no stats").splitlines() or ["no stats"]
                except Exception as e:
                    stats_lines = [f"stats error: {e}"]
                continue
            elif key in ("r", "R", " "):
                data, err = fetch_status(url, token)
                last_poll = time.time()
                continue
            else:
                continue
            if action:
                cur = parse_status(data) if data else None
                if not (cur and cur.get("has_toggle")):
                    toast = "No toggle configured"
                    toast_until = time.time() + 3
                    continue
                tid = (cur.get("toggle_id") or "") or _resolve_toggle_id(url, token)
                res, e = send_toggle(url, token, action, tid=tid)
                toast = summarize_toggle(res, action, cur.get("toggle_label") or "Toggle") or f"{action}: {'ok' if res else (e or 'fail')}"
                toast_until = time.time() + 4
                changed = bool(res)
                data, err = fetch_status(url, token)
                last_poll = time.time()
    finally:
        try:
            termios.tcsetattr(fd, termios.TCSADRAIN, old_tty)
        except Exception:
            pass
        try:
            os.write(1, b"\x1b[?25h\x1b[?1049l")
        except OSError:
            pass
    return 0


def summarize_toggle(res, action, fallback_label="Toggle"):
    """Build a 1-line summary of a toggle response."""
    if not isinstance(res, dict):
        return ""
    toggle = res.get("toggle") if isinstance(res.get("toggle"), dict) else res
    label = toggle.get("label") or toggle.get("name") or res.get("label") or res.get("name") or fallback_label
    if toggle.get("level") is None:
        return f"{label}: {'ON' if toggle.get('on') else 'OFF'}"
    detail = toggle.get("detail", "") if isinstance(toggle, dict) else ""
    parsed = parse_orch_detail(detail, toggle)
    if not parsed["on"]:
        return f"{label}: OFF ({parsed['name']})" if parsed["name"] else f"{label}: OFF"
    head = f"{label}: {parsed['level']}% {parsed['name']}" if parsed["name"] else f"{label}: {parsed['level']}%"
    parts = [head]
    if parsed["rules"]:
        parts.append(f"({parsed['rules']})")
    tail = ""
    if parsed["model"]:
        tail = parsed["model"]
        if parsed["slots"]:
            tail += f" ({parsed['slots']})"
    line = " ".join(parts)
    if tail:
        line += f" | {tail}"
    return line


def main():
    ap = argparse.ArgumentParser(prog="lights")
    ap.add_argument("action", nargs="?")
    ap.add_argument("arg2", nargs="?")
    ap.add_argument("--once", "-1", action="store_true")
    ap.add_argument("--plain", action="store_true")
    ap.add_argument("--width", type=int)
    ap.add_argument("--interval", type=float, default=2.0)
    ap.add_argument("--bar", action="store_true")
    ap.add_argument("--bar-plain", action="store_true")
    ap.add_argument("--tmux-on", action="store_true")
    ap.add_argument("--tmux-off", action="store_true")
    args = ap.parse_args()
    url, token = get_url(), get_token()

    if args.tmux_on or args.tmux_off:
        return tmux_apply(args.tmux_on)
    if args.bar or args.bar_plain:
        print(bar_string(url, token, plain=args.bar_plain))
        return 0
    if args.action == "stats":
        fb = _toggle_cmd() or (str(DS41_BIN) if DS41_BIN.exists() else None)
        if not fb:
            print("No local toggle stats script configured", file=sys.stderr)
            return 1
        try:
            p = subprocess.run([fb, "stats", "today"], capture_output=True, text=True, timeout=10)
            print(p.stdout or p.stderr)
            return p.returncode
        except Exception as e:
            print(f"stats error: {e}", file=sys.stderr)
            return 1
    if args.action == "close":
        sid = args.arg2 or ""
        if not sid:
            print("usage: lights close <sid>", file=sys.stderr)
            return 2
        res, e = send_close(url, token, sid)
        if res:
            print(res.get("message") or res.get("result") or "closed")
            return 0
        print(f"close {sid}: {e or 'fail'}")
        return 1
    if args.action == "status":
        args.once, args.plain = True, True
    if args.action and not args.once:
        a = args.action
        if a.isdigit() and 10 <= int(a) <= 90:
            a = f"set:{int(a)}"
        data, _ = fetch_status(url, token, timeout=2.0)
        cur = parse_status(data) if data else None
        tid = (cur.get("toggle_id") if cur else "") or _resolve_toggle_id(url, token)
        res, e = send_toggle(url, token, a, tid=tid)
        if res:
            summary = summarize_toggle(res, a, (cur or {}).get("toggle_label") or "Toggle")
            print(summary or f"{a}: ok")
            if (cur and cur.get("toggle_id") == "ds41" and cur.get("has_level")
                    and (a.startswith("set:") or a in ("up", "down", "toggle", "standard"))):
                print("(Next agy session uses new %)")
            return 0
        print(f"{a}: {e or 'fail'}")
        return 1
    if args.once or not (sys.stdin.isatty() and sys.stdout.isatty()):
        data, err = fetch_status(url, token)
        w = args.width or shutil.get_terminal_size((40, 20)).columns
        h = shutil.get_terminal_size((40, 20)).lines
        print(render_screen(data, w, h, err=err, plain=args.plain))
        return 0
    return run_tui(args)


if __name__ == "__main__":
    sys.exit(main())