#!/usr/bin/env python3
"""Status endpoint for the Agent Lights pill (+ close a session from the pill's right-click menu).

One dot per agent session running in a terminal tab. Two Claude tabs = two Claude dots. An agent
with no tab shows one empty ring. Each agent gets a short tag drawn next to its dots: its first
letter, or two capitals when another agent on this machine starts with the same one (Claude and
Codex -> CL, CX; capitals because a small lowercase l looks like an I). ~/.config/agent-lights/config.json lists the agents to show and can set your own:
  {"agents": ["claude", "codex", "hermes"], "tags": {"codex": "X"}}

GET /status ->
  {"dotstr": "C:green,C:yellow,G:off,H:red",      # what old pills draw, left to right
   "rows": "<one line per dot, tab-separated: tag color window id label text open-target>",
   "lights": {"claude": "yellow", ...},             # worst state per agent
   "light": "<worst overall>", "tip": "<hover text, same order>", "sessions": [...], "ts": ...}

"closed": recently ended terminal sessions, one line each: tag TAB id TAB text (the pill's Reopen menu).
"pills": who polled /status in the last 24 h (address, pill version, token ok / wrong / none sent, seconds ago). If your pill
  isn't listed, it isn't running or can't reach this machine; its own log is %APPDATA%\\AgentLights\\pill.log.

POST /close  (body id=<session id>) -> ends that agent session:
  a tmux pane that only runs the agent is killed (its tmux session goes with it); otherwise the agent
  gets SIGTERM, then SIGKILL after 5 s. Only live terminal sessions recorded by our own hooks qualify.

Dot colors: red = needs you (permission / question) or the last turn errored · yellow = working ·
green = finished / interrupted, waiting for you · off = no session.
window = 0 when the session runs in a tmux session nobody is attached to (no window shows it anywhere);
the pill draws those as a hollow ring and offers Open (attach it in a new tab) or Close.
A session disappears as soon as its process exits (pid + start time recorded by the hook);
background sessions and headless/cron runs (term=false) are never shown.

Auth: /status and /close need the header X-Agent-Lights-Token: <token> and a loopback, Tailscale or
private-network source address. The token lives in ~/.config/agent-lights/token (created on first start,
mode 600); the pill reads its copy from %APPDATA%\\AgentLights\\config.json. /health is open.

Env: AGENT_LIGHTS_PORT (8777), AGENT_LIGHTS_BIND (0.0.0.0; 127.0.0.1 = same machine / ssh tunnel only),
AGENT_LIGHTS_STATE_DIR (~/.local/state/agent-lights/sessions), AGENT_LIGHTS_TOKEN_FILE, AGENT_LIGHTS_CONFIG.
"""
from __future__ import annotations

import glob
import hmac
import ipaddress
import json
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

_HOST_DIR = os.path.dirname(os.path.abspath(__file__))
if _HOST_DIR not in sys.path:
    sys.path.insert(0, _HOST_DIR)
import proc_compat as _pc

STATE_DIR = os.environ.get("AGENT_LIGHTS_STATE_DIR") or os.path.expanduser("~/.local/state/agent-lights/sessions")
STATE_ROOT = os.path.dirname(STATE_DIR.rstrip("/"))
CLOSED_DIR = os.path.join(STATE_ROOT, "closed")   # recently ended, for Reopen
SUBAGENT_DIR = os.environ.get("AGENT_LIGHTS_SUBAGENT_DIR") or os.path.join(STATE_ROOT, "subagents")
USAGE_POLL_S = int(os.environ.get("AGENT_LIGHTS_USAGE_POLL_S", "60"))
USAGE_ERROR_BACKOFF_S = 180
USAGE_MAX_STALE_S = 30 * 60
CLOSED_KEEP, CLOSED_MAX_S = 10, 24 * 3600
PORT = int(os.environ.get("AGENT_LIGHTS_PORT", "8777"))
BIND = os.environ.get("AGENT_LIGHTS_BIND", "0.0.0.0")
TOKEN_FILE = os.environ.get("AGENT_LIGHTS_TOKEN_FILE") or os.path.expanduser("~/.config/agent-lights/token")
CONFIG_FILE = os.environ.get("AGENT_LIGHTS_CONFIG") or os.path.expanduser("~/.config/agent-lights/config.json")
CLAUDE_PROJECTS = os.path.expanduser("~/.claude/projects")
# agent key (the --agent name its hook uses) -> (name, tag when another agent here shares its first letter)
KNOWN = {
    "antigravity": ("Antigravity", "AG"),
    "claude": ("Claude", "CL"), "codex": ("Codex", "CX"), "cursor": ("Cursor", "CU"), "copilot": ("Copilot", "CO"),
    "crush": ("Crush", "CR"), "gemini": ("Gemini", "GE"), "grok": ("Grok", "GK"), "goose": ("Goose", "GO"),
    "hermes": ("Hermes", "HE"), "opencode": ("opencode", "OP"), "openclaw": ("OpenClaw", "OC"),
    "qwen": ("Qwen", "QW"), "kiro": ("Kiro", "KI"), "droid": ("Droid", "DR"), "amp": ("Amp", "AM"),
    "aider": ("Aider", "AD"),
}
WORKING_STALE_S = 30 * 60   # "working" with no event for 30 min -> show green, it's probably idle
SUBAGENT_STALE_S = WORKING_STALE_S   # safety sweep if a subagent crashed without firing Stop
DROP_S = {"done": 24 * 3600, "working": 24 * 3600, "needs_you": 24 * 3600, "error": 24 * 3600, "ended": 60}
COLOR = {"working": "yellow", "stale": "green", "done": "green", "interrupted": "green",
         "needs_you": "red", "os_prompt": "red", "error": "red", "subagent": "subagent"}
RANK = {"red": 4, "yellow": 3, "subagent": 2, "green": 1, "off": 0}
WORDS = {"working": "working", "done": "done", "needs_you": "NEEDS YOU", "os_prompt": "OS POPUP",
         "error": "ERROR", "stale": "quiet", "interrupted": "interrupted", "subagent": "subagent working"}
ID_RE = re.compile(r"^[A-Za-z0-9_.-]{1,120}$")
TMUX_TARGET_RE = re.compile(r"^[A-Za-z0-9_.:-]{1,120}$")   # the pill only attaches to names like this
PLACEHOLDER_RE = re.compile(r"^[a-z0-9_.]+-p\d+\.json$")
# loopback, Tailscale (CGNAT + its IPv6 ULA), private LANs, WSL/docker bridges
ALLOWED_NETS = [ipaddress.ip_network(n) for n in
                ("127.0.0.0/8", "::1/128", "100.64.0.0/10", "fc00::/7",
                 "192.168.0.0/16", "10.0.0.0/8", "172.16.0.0/12")]
CLK_TCK = _pc.clk_tck()
MY_UID = _pc.my_uid()
_cache = {"tmux_t": 0.0, "tmux": {}, "tx": {}, "cfg_key": None, "cfg": {}, "recs": {}, "agy_t": 0.0,
          "os_prompt_t": 0.0, "os_prompt": ""}
_os_prompt_lock = threading.Lock()
_toggle_lock = threading.Lock()
_toggle_refresh_lock = threading.Lock()
_toggle_action_lock = threading.Lock()
_toggle_cache = {"ts": 0.0, "entries": [], "rows": []}
TOGGLE_POLL_S = 10.0
TOGGLE_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,32}$")
_usage_lock = threading.Lock()
_usage_state = {
    "agy_data": None,       # last parsed antigravity usage dict
    "agy_ts": 0.0,          # epoch when agy_data was fetched
    "agy_try_ts": 0.0,      # epoch of last attempt (including errors)
    "agy_err": False,
    "agy_inflight": False,
    "agy_disk_loaded": False,
}


# ---------- which agents, and their tags ----------
def _config() -> dict:
    """~/.config/agent-lights/config.json (re-read when it changes). Bad or missing file = {}."""
    try:
        st = os.stat(CONFIG_FILE)
        key = (st.st_size, st.st_mtime_ns)
    except OSError:
        return {}
    if _cache["cfg_key"] != key:
        try:
            with open(CONFIG_FILE) as f:
                cfg = json.load(f)
            _cache["cfg"] = cfg if isinstance(cfg, dict) else {}
        except Exception:
            _cache["cfg"] = {}
        _cache["cfg_key"] = key
    return _cache["cfg"]


def _name(agent: str) -> str:
    return KNOWN.get(agent, (agent.title(),))[0]


def _clean_tag(t) -> str:
    return re.sub(r"[\s,:]", "", str(t))[:3]


def _tags(agents: list, cfg: dict) -> dict:
    """agent -> short tag: the first letter, two letters when two agents here share it, or your own."""
    mine = {a: _clean_tag(t) for a, t in (cfg.get("tags") or {}).items() if _clean_tag(t)}
    first = {}
    for a in agents:
        if a not in mine:
            first.setdefault(_name(a)[:1].upper(), []).append(a)
    taken = set(mine.values())
    tags = {}
    for a in agents:
        if a in mine:
            tags[a] = mine[a]
            continue
        f = _name(a)[:1].upper()
        if len(first[f]) == 1 and f not in taken:
            tags[a] = f
        else:
            tags[a] = KNOWN[a][1] if a in KNOWN else _name(a)[:2].upper()
    return tags


def _agents(cfg: dict, sessions: list, closed: list) -> list:
    """Agents with a slot on the pill: the configured ones, then any other that has a session."""
    out = [a for a in (cfg.get("agents") or []) if isinstance(a, str)] or ["claude"]
    for a in [s["agent"] for s in sessions] + [r.get("agent") or sid.split("-", 1)[0] for _t, sid, r in closed]:
        if a and a not in out:
            out.append(a)
    return out


def _archive(path: str, rec: dict, now: float) -> None:
    """Session over: remember it for Reopen (terminal sessions with a real id only), then drop it."""
    name = os.path.basename(path)
    if rec.get("pid") and rec.get("term") is not False and not name.startswith("hermes-ask-") \
            and not PLACEHOLDER_RE.match(name):
        try:
            os.makedirs(CLOSED_DIR, exist_ok=True)
            rec = dict(rec, closed_ts=now)
            tmp = os.path.join(CLOSED_DIR, f".{name}.{os.getpid()}.tmp")
            with open(tmp, "w") as f:
                json.dump(rec, f)
            os.replace(tmp, os.path.join(CLOSED_DIR, name))
        except OSError:
            pass
    try:
        os.remove(path)
    except OSError:
        pass
    _cache["recs"].pop(name, None)


def _closed(now: float, live_ids: set) -> list:
    out = []
    try:
        names = [n for n in os.listdir(CLOSED_DIR) if n.endswith(".json")]
    except FileNotFoundError:
        return out
    for name in names:
        p = os.path.join(CLOSED_DIR, name)
        try:
            with open(p) as f:
                rec = json.load(f)
        except Exception:
            continue
        if now - float(rec.get("closed_ts", 0)) > CLOSED_MAX_S:
            try:
                os.remove(p)
            except OSError:
                pass
            continue
        if name[:-5] not in live_ids:
            out.append((float(rec.get("closed_ts", 0)), name[:-5], rec))
    out.sort(reverse=True)
    for _ts, sid, _rec in out[CLOSED_KEEP:]:
        try:
            os.remove(os.path.join(CLOSED_DIR, sid + ".json"))
        except OSError:
            pass
    return out[:CLOSED_KEEP]


def _ago(s: int) -> str:
    return f"{s}s" if s < 60 else f"{s // 60}m" if s < 3600 else f"{s // 3600}h"


def _stat(pid: int):
    """-> (comm, ppid, tty_nr, starttime) cross-platform via proc_compat."""
    return _pc.stat_proc(pid)


def _alive(rec: dict):
    """True / False when the record names its process; None for old records without one."""
    pid = rec.get("pid")
    if not pid:
        return None
    return _pc.is_alive(int(pid), str(rec.get("start") or ""))


def _zombie(pid: int) -> bool:
    """Exited, but its parent hasn't collected it yet (tmux can leave a closed pane's agent like this)."""
    return _pc.is_zombie(pid)


def _boot_time() -> float:
    return _pc.boot_time()


BOOT = _boot_time()


# ---------- where is the tab? ----------
def _tmux_panes() -> dict:
    """pane_pid -> {target, pane, session, attached} for every tmux pane (cached ~1.5 s)."""
    now = time.time()
    if now - _cache["tmux_t"] < 5.0:
        return _cache["tmux"]
    panes = {}
    try:
        out = subprocess.run(
            ["tmux", "list-panes", "-a", "-F",
             "#{pane_pid}\t#{pane_id}\t#{session_name}\t#{window_index}\t#{pane_index}\t#{session_attached}"],
            capture_output=True, text=True, timeout=2).stdout
        for line in out.splitlines():
            f = line.split("\t")
            if len(f) == 6 and f[0].isdigit():
                panes[int(f[0])] = {"pane": f[1], "session": f[2], "target": f"{f[2]}:{f[3]}.{f[4]}",
                                    "attached": f[5] not in ("", "0")}
    except Exception:
        pass
    _cache["tmux_t"], _cache["tmux"] = now, panes
    return panes


def _argv(pid: int) -> list:
    return _pc.argv(pid)


def _dedicated_wrapper(pid: int, comm: str) -> bool:
    """True when a process between the tmux pane root and the agent is a non-interactive wrapper
    (e.g. `sh -c ... systemd-run ... claude`), not an interactive shell waiting at a prompt."""
    if comm in ("systemd-run", "env", "nice", "timeout", "nohup"):
        return True
    if comm in ("sh", "bash", "dash", "zsh", "fish"):
        args = _argv(pid)[1:]
        return "-c" in args
    return False


def _tab(rec: dict) -> dict:
    """What kind of terminal the agent sits in: tmux (attached or not), a plain ssh tab, or a desktop window."""
    try:
        pid = int(rec.get("pid") or 0)
    except (TypeError, ValueError):
        pid = 0
    if pid <= 1:
        return {"kind": "unknown", "window": True}
    panes = _tmux_panes()
    child, cur, dedicated = None, pid, True
    for _ in range(12):
        if cur <= 1:
            break
        try:
            comm, ppid, _tty, _start = _stat(cur)
        except Exception:
            break
        if cur != pid and not _dedicated_wrapper(cur, comm):
            dedicated = False
        if cur in panes:
            p = panes[cur]
            return {"kind": "tmux", "window": p["attached"], "tmux": p["target"], "pane": p["pane"],
                    "pane_is_agent": cur == pid or dedicated}
        if comm.startswith("sshd"):
            since = ""
            try:
                start = _pc.proc_start_epoch(child, _stat(child)[3]) if child else None
                since = time.strftime("%b %d %H:%M", time.localtime(start)) if start else ""
            except Exception:
                pass
            return {"kind": "ssh", "window": True, "since": since}
        if comm.startswith(("gnome-terminal", "kgx", "xterm", "konsole", "tilix", "alacritty", "kitty")):
            return {"kind": "desktop", "window": True}
        child, cur = cur, ppid
    return {"kind": "unknown", "window": True}


def _tab_words(t: dict) -> str:
    if t["kind"] == "tmux":
        return "tmux, open in a window" if t["window"] else "NO WINDOW (tmux, nobody attached)"
    if t["kind"] == "ssh":
        return "plain ssh tab" + (f" since {t['since']}" if t.get("since") else "") + " (no tmux)"
    if t["kind"] == "desktop":
        return "desktop terminal"
    return ""


# ---------- Esc-interrupted Claude turns ----------
def _transcript(rec: dict, sid: str) -> str:
    p = rec.get("transcript") or ""
    if p and os.path.isfile(p):
        return p
    hits = glob.glob(os.path.join(CLAUDE_PROJECTS, "*", f"{glob.escape(sid)}.jsonl"))
    return hits[0] if hits else ""


def _interrupted(agent: str, path: str) -> bool:
    """True when the agent's transcript shows the last turn was interrupted (Esc). Claude Code and
    Codex fire no hook on Esc, so without this a stopped turn would stay yellow (or red)."""
    try:
        st = os.stat(path)
    except OSError:
        return False
    key = (st.st_size, st.st_mtime_ns)
    hit = _cache["tx"].get(path)
    if hit and hit[0] == key:
        return hit[1]
    result = False
    try:
        with open(path, "rb") as f:
            f.seek(max(0, st.st_size - 256 * 1024))
            lines = f.read().splitlines()
        result = (_codex_aborted if agent == "codex" else _claude_aborted)(lines)
    except Exception:
        result = False
    if len(_cache["tx"]) > 64:
        _cache["tx"].clear()
    _cache["tx"][path] = (key, result)
    return result


def _codex_aborted(lines: list) -> bool:
    """Codex rollout: the last turn event is turn_aborted (task_started / task_complete otherwise)."""
    for raw in reversed(lines):
        if b"event_msg" not in raw:
            continue
        try:
            d = json.loads(raw)
        except Exception:
            continue
        t = (d.get("payload") or {}).get("type")
        if t in ("turn_aborted", "task_started", "task_complete", "turn_started", "turn_complete"):
            return t == "turn_aborted"
    return False


def _claude_aborted(lines: list) -> bool:
    """Claude transcript: the last real entry is '[Request interrupted by user...]'."""
    for raw in reversed(lines):
        try:
            d = json.loads(raw)
        except Exception:
            continue
        if d.get("type") not in ("user", "assistant") or d.get("isSidechain") or d.get("isMeta"):
            continue
        content = (d.get("message") or {}).get("content")
        texts = [content] if isinstance(content, str) else [
            c.get("text", "") for c in (content or []) if isinstance(c, dict) and c.get("type") == "text"]
        if d["type"] == "user" and texts and all(t.startswith(("<command-", "<local-command")) for t in texts):
            continue   # slash-command echo, not a turn
        return d["type"] == "user" and any(t.startswith("[Request interrupted by user") for t in texts)
    return False


# ---------- live Antigravity discovery ----------
def _background(pid: int) -> bool:
    for _ in range(8):
        if pid <= 1:
            return False
        cmd = "\0".join(_argv(pid)).encode("utf-8", "replace")
        if not cmd:
            return False
        if b"bg-pty-host" in cmd or b"bg-spare" in cmd or b"daemon\0run" in cmd:
            return True
        try:
            pid = _stat(pid)[1]
        except Exception:
            return False
    return False


def _agy_presence_id(pid: int) -> str:
    """Open presence/<conversationId>.lock fd on an agy process, or '' if still at welcome screen."""
    for target in _pc.proc_fd_targets(pid):
        if target.endswith(".lock") and "/presence/" in target:
            return os.path.basename(target)[:-5]
    return ""


def _discover_agy(now: float, tracked_procs: set) -> bool:
    """Antigravity CLI fires SessionStart on the first prompt, not on TUI launch. Record any live
    interactive `agy` terminal tab that hasn't fired a hook yet so it shows up green right away (and
    already-open tabs show up immediately). Returns True if any new session file was written."""
    if now - _cache["agy_t"] < 6.0:
        return False
    _cache["agy_t"] = now
    added = False
    for info in _pc.list_procs_snapshot(comm_filter="agy", uid_filter=MY_UID):
        pid = info["pid"]
        tty = info["tty"]
        start = info["start"]
        if tty == 0 or (pid, start) in tracked_procs or info["zombie"]:
            continue
        argv = _argv(pid)
        if any(a in ("-p", "--print", "--prompt", "acp", "remote-control")
               or a.startswith(("-p=", "--print=", "--prompt=")) for a in argv[1:]):
            continue
        if _background(pid):
            continue
        sid = _agy_presence_id(pid) or f"p{pid}"
        sid = sid.replace("/", "_")[:80]
        fname = f"antigravity-{sid}.json"
        path = os.path.join(STATE_DIR, fname)
        cwd = _pc.proc_cwd(pid)
        start_ep = _pc.proc_start_epoch(pid, start)
        first_ts = start_ep if start_ep else now
        rec = {
            "agent": "antigravity",
            "state": "done",
            "event": "discovered",
            "where": os.path.basename(cwd.rstrip("/")) or "~",
            "cwd": cwd,
            "proc_cwd": cwd,
            "ts": first_ts,
            "first_ts": first_ts,
            "pid": pid,
            "start": start,
            "term": True,
        }
        if argv and argv[0].startswith("/"):
            rec["argv0"] = argv[0]
        try:
            os.makedirs(STATE_DIR, exist_ok=True)
            tmp = os.path.join(STATE_DIR, f".{fname}.{os.getpid()}.tmp")
            with open(tmp, "w") as f:
                json.dump(rec, f)
            os.replace(tmp, path)
            _cache["recs"].pop(fname, None)
            added = True
        except OSError:
            pass
    return added


# ---------- snapshot ----------
def _read_rec(path: str, name: str):
    """Read a session JSON file, caching parsed contents by (size, mtime_ns)."""
    try:
        st = os.stat(path)
    except OSError:
        _cache["recs"].pop(name, None)
        return None
    key = (st.st_size, st.st_mtime_ns)
    hit = _cache["recs"].get(name)
    if hit and hit[0] == key:
        return hit[1]
    try:
        with open(path) as f:
            rec = json.load(f)
    except Exception:
        return None
    _cache["recs"][name] = (key, rec)
    return rec


def _load_subagents(now: float) -> tuple[dict, dict]:
    """Active subagent records under SUBAGENT_DIR, counted by (agent, parent sid) and by parent pid."""
    by_sid, by_pid = {}, {}
    try:
        names = [n for n in os.listdir(SUBAGENT_DIR) if n.endswith(".json")]
    except OSError:
        return by_sid, by_pid
    for name in names:
        p = os.path.join(SUBAGENT_DIR, name)
        try:
            with open(p) as f:
                rec = json.load(f)
        except Exception:
            continue
        if not isinstance(rec, dict):
            continue
        try:
            age = now - float(rec.get("ts", 0))
        except (TypeError, ValueError):
            continue
        if age > SUBAGENT_STALE_S:
            try:
                os.remove(p)
            except OSError:
                pass
            continue
        if rec.get("parent_pid"):
            if _alive({"pid": rec.get("parent_pid"), "start": rec.get("parent_start")}) is False:
                try:
                    os.remove(p)
                except OSError:
                    pass
                continue
        agent = rec.get("agent") or ""
        sids = []
        if rec.get("parent_sid"):
            sids.append(rec.get("parent_sid"))
        for ps in rec.get("parent_sids") or []:
            if ps and ps not in sids:
                sids.append(ps)
        for ps in sids:
            by_sid[(agent, ps)] = by_sid.get((agent, ps), 0) + 1
        if rec.get("parent_pid"):
            try:
                k = (agent, int(rec["parent_pid"]), str(rec.get("parent_start") or ""))
            except (TypeError, ValueError):
                k = None
            if k is not None:
                by_pid[k] = by_pid.get(k, 0) + 1
    return by_sid, by_pid


def _active_os_prompt(now: float, cfg: dict) -> str:
    """Detect an on-screen macOS system permission/approval popup (cached 2s, thread-safe, zero TCC prompts)."""
    if not cfg.get("detect_os_popups", True):
        return ""
    with _os_prompt_lock:
        if now - _cache["os_prompt_t"] >= 2.0:
            try:
                _cache["os_prompt"] = _pc.macos_system_prompt()
            except Exception:
                _cache["os_prompt"] = ""
            _cache["os_prompt_t"] = now
        return _cache["os_prompt"]


def _load_sessions(now: float, cfg: dict | None = None) -> list:
    if cfg is None:
        cfg = _config()
    for attempt in range(2):
        sessions = []
        tracked_procs = set()
        try:
            names = [n for n in os.listdir(STATE_DIR) if n.endswith(".json")]
        except FileNotFoundError:
            names = []
        name_set = set(names)
        for stale_k in [k for k in _cache["recs"] if k not in name_set]:
            _cache["recs"].pop(stale_k, None)
        for name in names:
            p = os.path.join(STATE_DIR, name)
            rec = _read_rec(p, name)
            if not isinstance(rec, dict):
                continue
            age = now - float(rec.get("ts", 0))
            st = rec.get("state", "done")
            alive = _alive(rec)
            if alive is False:
                _archive(p, rec, now)
                continue
            # drop tombstones, very old records, and non-terminal (gateway/cron) files quickly
            max_age = 60 if rec.get("term") is False else DROP_S.get(st, 6 * 3600)
            if age > max_age or (alive is None and age > 6 * 3600):
                try:
                    os.remove(p)
                except OSError:
                    pass
                _cache["recs"].pop(name, None)
                continue
            if st == "ended" or rec.get("term") is False:
                continue
            if rec.get("pid") and rec.get("start"):
                tracked_procs.add((int(rec["pid"]), str(rec["start"])))
            sid = name[:-5]
            agent = rec.get("agent") or sid.split("-", 1)[0]
            if st in ("working", "needs_you") and agent in ("claude", "codex"):
                tx = _transcript(rec, sid.split("-", 1)[1] if "-" in sid else sid) if agent == "claude" \
                    else str(rec.get("transcript") or "")
                if tx and _interrupted(agent, tx):
                    st = "interrupted"
            tab = _tab(rec)
            sessions.append({"id": sid, "agent": agent, "state": st, "where": str(rec.get("where", "")),
                             "age_s": int(age), "first": float(rec.get("first_ts", rec.get("ts", 0))),
                             "window": bool(tab["window"]), "tab": tab["kind"], "tab_words": _tab_words(tab),
                             "tmux": tab.get("tmux", ""), "_proc": (agent, rec.get("pid"), rec.get("start")),
                             "_ts": float(rec.get("ts", 0))})
        if attempt == 0 and _discover_agy(now, tracked_procs):
            continue
        break
    # one window shows one conversation: when two sessions sit in the same process (Codex /new, or a
    # resume inside a running agent), only the most recently active one gets the dot
    newest = {}
    for s in sessions:
        k = s["_proc"]
        if k[1] and (k not in newest or s["_ts"] > newest[k]["_ts"]):
            newest[k] = s
    sessions = [s for s in sessions if not s["_proc"][1] or newest[s["_proc"]] is s]
    sub_by_sid, sub_by_pid = _load_subagents(now)
    for s in sessions:
        raw_sid = s["id"].split("-", 1)[1] if "-" in s["id"] else s["id"]
        n_sub = sub_by_sid.get((s["agent"], raw_sid), 0)
        if n_sub == 0 and s["_proc"][1]:
            n_sub = sub_by_pid.get((s["agent"], int(s["_proc"][1]), str(s["_proc"][2] or "")), 0)
        s["subagents"] = n_sub
    # Check for an on-screen macOS permission/approval popup BEFORE applying WORKING_STALE_S so a
    # blocked agent (or active subagent) keeps blinking red even after 30 min instead of flipping green.
    has_active = any(
        s["state"] == "working" or (s["subagents"] > 0 and COLOR.get(s["state"], "green") == "green")
        for s in sessions
    )
    os_prompt = _active_os_prompt(now, cfg) if has_active else ""
    for s in sessions:
        if s["state"] == "working":
            if os_prompt:
                s["state"] = "os_prompt"
                s["os_prompt"] = os_prompt
            elif s["age_s"] > WORKING_STALE_S:
                s["state"] = "stale"
        if s["subagents"] > 0 and COLOR.get(s["state"], "green") == "green":
            if os_prompt:
                s["state"] = "os_prompt"
                s["os_prompt"] = os_prompt
            else:
                s["state"] = "subagent"
    for s in sessions:
        del s["_proc"], s["_ts"]
    sessions.sort(key=lambda s: s["first"])
    return sessions


def _clean(s: str) -> str:
    return re.sub(r"[\t\r\n]+", " ", str(s))


# ---------- live service usage (5h / weekly battery %) ----------
def _parse_iso_epoch(val) -> float | None:
    if val is None or isinstance(val, bool):
        return None
    if isinstance(val, (int, float)):
        v = float(val)
        if v <= 86400:
            return None
        return v / 1000.0 if v > 1e12 else v
    if not isinstance(val, str) or not val.strip():
        return None
    s = val.strip()
    if s.startswith("1970-01-01"):
        return None
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(s)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        ts = dt.timestamp()
        return ts if ts > 86400 else None
    except ValueError:
        return None


def _fmt_reset_in(reset_ts: float | None, now: float) -> str:
    if not reset_ts:
        return ""
    rem = int(reset_ts - now)
    if rem <= 0:
        return "soon"
    days, rem = divmod(rem, 86400)
    hours, rem = divmod(rem, 3600)
    mins = rem // 60
    if days > 0:
        return f"{days}d {hours}h"
    if hours > 0:
        return f"{hours}h {mins}m"
    return f"{max(1, mins)}m"


def _find_agy_bin() -> str:
    found = shutil.which("agy")
    if found:
        return found
    for cand in (os.path.expanduser("~/.local/bin/agy"), os.path.expanduser("~/.gemini/antigravity-cli/bin/agy")):
        if os.path.isfile(cand) and os.access(cand, os.X_OK):
            return cand
    return ""


def _save_usage_file(name: str, data: dict) -> None:
    try:
        os.makedirs(STATE_ROOT, exist_ok=True)
        path = os.path.join(STATE_ROOT, name)
        tmp = f"{path}.{os.getpid()}.tmp"
        with open(tmp, "w") as f:
            json.dump(data, f)
        os.replace(tmp, path)
    except OSError:
        pass


def _load_usage_file(name: str) -> dict | None:
    try:
        with open(os.path.join(STATE_ROOT, name)) as f:
            d = json.load(f)
        return d if isinstance(d, dict) else None
    except Exception:
        return None


def _fetch_agy_usage_sync() -> dict | None:
    """Query Antigravity CLI's read-only /usage and /credits commands (0 tokens, no conversation)."""
    agy = _find_agy_bin()
    if not agy:
        return None
    try:
        r = subprocess.run(
            [agy, "-p", "/usage", "--output-format", "json"],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=15,
        )
        if r.returncode != 0 or not r.stdout.strip():
            return None
        payload = json.loads(r.stdout)
    except Exception:
        return None
    groups_raw = (((payload.get("command") or {}).get("data") or {}).get("groups")) or []
    if not isinstance(groups_raw, list) or not groups_raw:
        return None

    groups = []
    five_candidates = []
    week_candidates = []
    for g in groups_raw:
        if not isinstance(g, dict):
            continue
        gname = str(g.get("name") or "").strip() or "Models"
        short_g = "Gemini" if "gemini" in gname.lower() else ("Claude/GPT" if ("claude" in gname.lower() or "gpt" in gname.lower()) else gname)
        g_five, g_five_rst, g_week, g_week_rst = None, None, None, None
        for b in (g.get("buckets") or []):
            if not isinstance(b, dict):
                continue
            frac = b.get("remaining_fraction")
            if frac is None or isinstance(frac, bool):
                continue
            try:
                pct = max(0, min(100, int(round(float(frac) * 100.0))))
            except (TypeError, ValueError):
                continue
            win = str(b.get("window") or "").lower()
            rst = _parse_iso_epoch(b.get("reset_time"))
            if win == "5h":
                g_five, g_five_rst = pct, rst
                five_candidates.append((pct, rst, short_g))
            elif win == "weekly":
                g_week, g_week_rst = pct, rst
                week_candidates.append((pct, rst, short_g))
        if g_five is not None or g_week is not None:
            groups.append({
                "name": short_g,
                "five_h": g_five,
                "five_h_reset_ts": g_five_rst,
                "weekly": g_week,
                "weekly_reset_ts": g_week_rst,
            })

    if not five_candidates and not week_candidates:
        return None

    # Show the lowest (most constrained) remaining % across model groups so no limit sneaks up on you
    five_pick = min(five_candidates, key=lambda x: (x[0], 0 if x[1] else 1)) if five_candidates else None
    week_pick = min(week_candidates, key=lambda x: (x[0], 0 if x[1] else 1)) if week_candidates else None

    credits_val = None
    try:
        rc = subprocess.run(
            [agy, "-p", "/credits", "--output-format", "json"],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10,
        )
        if rc.returncode == 0 and rc.stdout.strip():
            cp = json.loads(rc.stdout)
            rem = (((cp.get("command") or {}).get("data") or {}).get("remaining_credits"))
            if isinstance(rem, (int, float)) and not isinstance(rem, bool):
                credits_val = int(rem) if float(rem).is_integer() else round(float(rem), 2)
    except Exception:
        pass

    return {
        "agent": "antigravity",
        "ts": time.time(),
        "five_h": five_pick[0] if five_pick else None,
        "five_h_reset_ts": five_pick[1] if five_pick else None,
        "weekly": week_pick[0] if week_pick else None,
        "weekly_reset_ts": week_pick[1] if week_pick else None,
        "credits": credits_val,
        "groups": groups,
    }


def _refresh_agy_bg() -> None:
    try:
        res = _fetch_agy_usage_sync()
        now = time.time()
        with _usage_lock:
            _usage_state["agy_try_ts"] = now
            if res is not None:
                _usage_state["agy_data"] = res
                _usage_state["agy_ts"] = res["ts"]
                _usage_state["agy_err"] = False
            else:
                _usage_state["agy_err"] = True
        if res is not None:
            _save_usage_file("usage-antigravity.json", res)
    finally:
        with _usage_lock:
            _usage_state["agy_inflight"] = False


def _get_agy_usage(now: float) -> dict | None:
    need_refresh = False
    with _usage_lock:
        interval = USAGE_ERROR_BACKOFF_S if _usage_state["agy_err"] else USAGE_POLL_S
        age_try = now - _usage_state["agy_try_ts"]
        if not _usage_state["agy_disk_loaded"] or (_usage_state["agy_data"] is None and age_try >= interval):
            _usage_state["agy_disk_loaded"] = True
            saved = _load_usage_file("usage-antigravity.json")
            saved_ts = float(saved.get("ts") or 0) if saved else 0.0
            if saved and now - saved_ts < USAGE_MAX_STALE_S and saved_ts > _usage_state["agy_ts"]:
                _usage_state["agy_data"] = saved
                _usage_state["agy_ts"] = saved_ts
        age_data = now - _usage_state["agy_ts"]
        if not _usage_state["agy_inflight"] and age_try >= interval and (age_data >= USAGE_POLL_S or _usage_state["agy_data"] is None):
            _usage_state["agy_inflight"] = True
            need_refresh = True
        data = _usage_state["agy_data"]
        ts = _usage_state["agy_ts"]
    if need_refresh:
        threading.Thread(target=_refresh_agy_bg, daemon=True).start()
    if not data or now - ts > USAGE_MAX_STALE_S:
        return None
    return data


def _get_claude_usage(now: float) -> dict | None:
    rec = _load_usage_file("usage-claude.json")
    if not rec:
        return None
    ts = float(rec.get("ts") or 0)
    if now - ts > 6 * 3600:
        return None
    five = rec.get("five_h")
    five_rst = rec.get("five_h_reset_ts")
    week = rec.get("weekly")
    week_rst = rec.get("weekly_reset_ts")
    # If a window's reset timestamp has passed while idle, show 100% until Claude reports fresh usage
    if five_rst and now >= float(five_rst):
        five, five_rst = 100, None
    if week_rst and now >= float(week_rst):
        week, week_rst = 100, None
    if five is None and week is None:
        return None
    return {
        "agent": "claude",
        "ts": ts,
        "five_h": int(five) if five is not None else None,
        "five_h_reset_ts": float(five_rst) if five_rst else None,
        "weekly": int(week) if week is not None else None,
        "weekly_reset_ts": float(week_rst) if week_rst else None,
        "spend_limit": rec.get("spend_limit"),
    }


def _build_usage(active_agents: set, shown: list, tags: dict, now: float) -> tuple[list, list]:
    """Build usage entries + tab-separated pill rows ONLY for services with live sessions right now."""
    entries = []
    rows = []
    for agent in shown:
        if agent not in active_agents:
            continue
        raw = None
        if agent == "antigravity":
            raw = _get_agy_usage(now)
        elif agent == "claude":
            raw = _get_claude_usage(now)
        if not raw:
            continue
        five = raw.get("five_h")
        week = raw.get("weekly")
        if five is None and week is None:
            continue
        five_rst = _fmt_reset_in(raw.get("five_h_reset_ts"), now)
        week_rst = _fmt_reset_in(raw.get("weekly_reset_ts"), now)
        cred = raw.get("credits")
        cred_s = "" if cred is None else str(cred)

        detail_parts = []
        for g in (raw.get("groups") or []):
            gp = []
            if g.get("five_h") is not None:
                gr = _fmt_reset_in(g.get("five_h_reset_ts"), now)
                gp.append(f"5h {g['five_h']}%" + (f" ({gr})" if gr else ""))
            if g.get("weekly") is not None:
                gr = _fmt_reset_in(g.get("weekly_reset_ts"), now)
                gp.append(f"wk {g['weekly']}%" + (f" ({gr})" if gr else ""))
            if gp:
                detail_parts.append(f"{g['name']}: " + ", ".join(gp))
        if not detail_parts:
            p = []
            if five is not None:
                p.append(f"5h {five}%" + (f" ({five_rst})" if five_rst else ""))
            if week is not None:
                p.append(f"wk {week}%" + (f" ({week_rst})" if week_rst else ""))
            if p:
                detail_parts.append(", ".join(p))
        spend = raw.get("spend_limit")
        if isinstance(spend, dict) and spend.get("used_usd") is not None and spend.get("limit_usd") is not None:
            detail_parts.append(f"Spend: ${float(spend['used_usd']):.2f}/${float(spend['limit_usd']):.2f}")
        if cred is not None:
            detail_parts.append(f"AI credits: {cred_s}")

        detail = " | ".join(detail_parts)
        tag = tags.get(agent, _name(agent)[:1].upper())
        name = _name(agent)
        entry = {
            "agent": agent,
            "tag": tag,
            "name": name,
            "five_h": five,
            "five_h_reset": five_rst,
            "weekly": week,
            "weekly_reset": week_rst,
            "credits": cred,
            "detail": detail,
            "age_s": max(0, int(now - float(raw.get("ts") or now))),
        }
        entries.append(entry)
        rows.append("\t".join(_clean(x) for x in [
            tag,
            agent,
            name,
            "" if five is None else str(five),
            five_rst,
            "" if week is None else str(week),
            week_rst,
            cred_s,
            detail,
        ]))
    return entries, rows


# ---------- configurable on/off toggles (declared in ~/.config/agent-lights/config.json) ----------
def _toggle_specs(cfg: dict) -> list:
    specs = []
    for item in (cfg.get("toggles") or []):
        if not isinstance(item, dict):
            continue
        tid = str(item.get("id") or "").strip()
        cmd = str(item.get("cmd") or "").strip()
        if not TOGGLE_ID_RE.match(tid) or not cmd:
            continue
        label = _clean(str(item.get("label") or tid.upper()))[:16]
        name = _clean(str(item.get("name") or label))[:60]
        specs.append({"id": tid, "label": label, "name": name, "cmd": os.path.expanduser(cmd)})
    return specs


TOGGLE_ACTION_RE = re.compile(r"^(toggle|on|off|status|up|down|standard|set:(?:100|[1-9]?\d))$")


def _run_toggle_cmd(cmd: str, action: str, timeout: float = 10.0) -> dict | None:
    try:
        argv = [cmd, "set", action.split(":", 1)[1]] if action.startswith("set:") else [cmd, action]
        r = subprocess.run(
            argv,
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=timeout,
        )
        if r.returncode != 0 or not r.stdout.strip():
            return None
        data = json.loads(r.stdout.strip().splitlines()[-1])
        if not isinstance(data, dict) or ("error" in data and "on" not in data):
            return None
        return data
    except Exception:
        return None


def _opt_int(val, default: int, lo: int = -1, hi: int = 100) -> int:
    try:
        if val is None or isinstance(val, bool):
            return default
        return max(lo, min(hi, int(val)))
    except (TypeError, ValueError):
        return default


def _norm_health(st: dict, is_on: bool, ready: bool) -> str:
    h = str(st.get("health") or "").strip().lower()
    if h in ("ok", "partial", "down"):
        return h
    if h in ("degraded", "warming", "loading", "standby"):
        return "partial"
    if h in ("offline", "error", "unhealthy", "dead"):
        return "down"
    if ready:
        return "ok"
    return "down" if is_on else "ok"


def _build_toggles(cfg: dict, now: float, force: bool = False) -> tuple[list, list]:
    specs = _toggle_specs(cfg)
    if not specs:
        return [], []
    with _toggle_lock:
        if not force and (now - _toggle_cache["ts"]) < TOGGLE_POLL_S and len(_toggle_cache["entries"]) == len(specs):
            return list(_toggle_cache["entries"]), list(_toggle_cache["rows"])
    with _toggle_refresh_lock:
        with _toggle_lock:
            if not force and (time.time() - _toggle_cache["ts"]) < TOGGLE_POLL_S and len(_toggle_cache["entries"]) == len(specs):
                return list(_toggle_cache["entries"]), list(_toggle_cache["rows"])
        prev_by_id = {e["id"]: e for e in _toggle_cache.get("entries") or [] if isinstance(e, dict) and e.get("id")}
        entries, rows = [], []
        for sp in specs:
            st = _run_toggle_cmd(sp["cmd"], "status", timeout=4.5)
            if st is None:
                prev = prev_by_id.get(sp["id"]) or {}
                is_on = bool(prev.get("on", True))
                ready = False
                health = "down"
                model = _clean(str(prev.get("model") or ""))[:28]
                spec = _clean(str(prev.get("spec") or ""))[:28]
                detail = "Local AI probe timed out or failed"
                level = _opt_int(prev.get("level"), -1, -1, 100)
                step = _opt_int(prev.get("step"), 0, 0, 50)
                standard = _opt_int(prev.get("standard"), -1, -1, 100)
                max_lv = _opt_int(prev.get("max"), -1, -1, 100)
                min_lv = _opt_int(prev.get("min"), -1, -1, 100)
            else:
                is_on = bool(st.get("on", False))
                ready = bool(st.get("ready", is_on))
                health = _norm_health(st, is_on, ready)
                model = _clean(str(st.get("model") or st.get("active_model") or ""))[:28]
                spec = _clean(str(st.get("spec") or ""))[:28]
                detail = _clean(str(st.get("detail") or ("ON" if is_on else "OFF")))
                level = _opt_int(st.get("level"), -1, -1, 100)
                step = _opt_int(st.get("step"), 0, 0, 50)
                standard = _opt_int(st.get("standard"), -1, -1, 100)
                max_lv = _opt_int(st.get("max"), -1, -1, 100)
                min_lv = _opt_int(st.get("min"), -1, -1, 100)
            entry = {
                "id": sp["id"],
                "label": sp["label"],
                "name": sp["name"],
                "on": is_on,
                "ready": ready,
                "health": health,
                "model": model,
                "spec": spec,
                "detail": detail,
            }
            if level >= 0:
                entry["level"] = level
            if step > 0:
                entry["step"] = step
            if standard >= 0:
                entry["standard"] = standard
            if max_lv > 0:
                entry["max"] = max_lv
            if min_lv >= 0:
                entry["min"] = min_lv
            entries.append(entry)
            rows.append("\t".join(_clean(x) for x in [
                sp["id"],
                sp["label"],
                sp["name"],
                "1" if is_on else "0",
                "1" if ready else "0",
                detail,
                str(level) if level >= 0 else "",
                str(step) if step > 0 else "",
                str(standard) if standard >= 0 else "",
                str(max_lv) if max_lv > 0 else "",
                str(min_lv) if min_lv >= 0 else "",
                health,
                model,
                spec,
            ]))
        with _toggle_lock:
            _toggle_cache["ts"] = time.time()
            _toggle_cache["entries"] = entries
            _toggle_cache["rows"] = rows
        return entries, rows


def run_toggle(tid: str, action: str = "toggle") -> tuple:
    """-> (http code, result dict). Runs a toggle declared in ~/.config/agent-lights/config.json."""
    if not TOGGLE_ID_RE.match(tid or ""):
        return 400, {"ok": False, "error": "bad toggle id"}
    if not TOGGLE_ACTION_RE.match(action or ""):
        return 400, {"ok": False, "error": "bad toggle action"}
    cfg = _config()
    match = next((s for s in _toggle_specs(cfg) if s["id"] == tid), None)
    if not match:
        return 404, {"ok": False, "error": f"unknown toggle {tid}"}
    with _toggle_action_lock:
        res = _run_toggle_cmd(match["cmd"], action, timeout=12.0)
        if res is None:
            return 500, {"ok": False, "error": f"toggle command failed for {tid}"}
        with _toggle_lock:
            _toggle_cache["ts"] = 0.0
    level = _opt_int(res.get("level"), -1, -1, 100)
    step = _opt_int(res.get("step"), 0, 0, 50)
    standard = _opt_int(res.get("standard"), -1, -1, 100)
    max_lv = _opt_int(res.get("max"), -1, -1, 100)
    min_lv = _opt_int(res.get("min"), -1, -1, 100)
    is_on = bool(res.get("on", False))
    ready = bool(res.get("ready", is_on))
    health = _norm_health(res, is_on, ready)
    model = _clean(str(res.get("model") or res.get("active_model") or ""))[:28]
    spec = _clean(str(res.get("spec") or ""))[:28]
    print(f"toggle {tid} ({action}) -> on={is_on} ready={ready} health={health} level={level}", file=sys.stderr, flush=True)
    out = {
        "ok": True,
        "id": tid,
        "label": match["label"],
        "name": match["name"],
        "on": is_on,
        "ready": ready,
        "health": health,
        "model": model,
        "spec": spec,
        "detail": str(res.get("detail") or ""),
    }
    if level >= 0:
        out["level"] = level
    if step > 0:
        out["step"] = step
    if standard >= 0:
        out["standard"] = standard
    if max_lv > 0:
        out["max"] = max_lv
    if min_lv >= 0:
        out["min"] = min_lv
    return 200, out


def snapshot() -> dict:
    now = time.time()
    cfg = _config()
    sessions = _load_sessions(now, cfg)
    closed_recs = _closed(now, {s["id"] for s in sessions})
    agents = _agents(cfg, sessions, closed_recs)
    tags = _tags(agents, cfg)
    shown = [a for a in agents if a in (cfg.get("agents") or ["claude"]) or any(s["agent"] == a for s in sessions)]
    active_agents = {s["agent"] for s in sessions}
    hide_idle = bool(cfg.get("hide_idle"))
    dots, rows, lines, lights = [], [], [], {}
    for agent in shown:
        letter, name = tags[agent], _name(agent)
        mine = [s for s in sessions if s["agent"] == agent]
        if not mine:
            lights[agent] = "off"
            if not hide_idle:
                dots.append(f"{letter}:off")
                lines.append(f"{letter}  {name}: no tab")
                rows.append("\t".join([letter, "off", "1", "", letter, f"{name}: no tab", ""]))
            continue
        for i, s in enumerate(mine, 1):
            color = COLOR.get(s["state"], "green")
            s["label"] = f"{letter}{i}"
            state_word = WORDS.get(s["state"], s["state"])
            if s["state"] == "os_prompt" and s.get("os_prompt"):
                state_word = f"OS POPUP ({s['os_prompt']})"
            if s.get("subagents", 0) > 0:
                n = s["subagents"]
                noun = "subagent" if n == 1 else "subagents"
                if s["state"] == "subagent":
                    state_word = f"{n} {noun} working"
                else:
                    state_word += f" (+{n} {noun})"
            words = f"{state_word} - {s['where']} ({_ago(s['age_s'])})"
            dots.append(f"{letter}:{color}")
            lines.append(f"{letter}{i} {name}: {words}" + ("" if s["window"] else " - NO WINDOW"))
            target = s["tmux"] if TMUX_TARGET_RE.match(s["tmux"] or "") else ""
            text = f"{s['where']} - {state_word} {_ago(s['age_s'])}"
            if s["tab_words"]:
                text += f" - {s['tab_words']}"
            rows.append("\t".join(_clean(x) for x in
                                  [letter, color, "1" if s["window"] else "0", s["id"], s["label"],
                                   f"{name} {text}", target]))
        lights[agent] = max((COLOR.get(s["state"], "green") for s in mine), key=RANK.get)
    if not dots:
        dots.append("AI:off")
        rows.append("\t".join(["AI", "off", "1", "", "AI", "No active agent sessions", ""]))
        lines.append("No active agent sessions")
    usage_entries, usage_rows = _build_usage(active_agents, shown, tags, now)
    toggle_entries, toggle_rows = _build_toggles(cfg, now)
    if usage_entries:
        lines.append("")
        for u in usage_entries:
            up = []
            if u["five_h"] is not None:
                up.append(f"5h {u['five_h']}%" + (f" ({u['five_h_reset']})" if u["five_h_reset"] else ""))
            if u["weekly"] is not None:
                up.append(f"wk {u['weekly']}%" + (f" ({u['weekly_reset']})" if u["weekly_reset"] else ""))
            if u["credits"] is not None:
                up.append(f"credits {u['credits']}")
            lines.append(f"{u['name']} usage: " + " | ".join(up))
    if toggle_entries:
        lines.append("")
        for tg in toggle_entries:
            h = tg.get("health", "ok")
            state_tag = "ON" if tg["on"] else "OFF"
            if tg["on"] and h == "down":
                state_tag = "LOCAL AI DOWN"
            elif tg["on"] and h == "partial":
                state_tag = "LOCAL AI PARTIAL"
            ms = " ".join(x for x in (tg.get("model"), tg.get("spec")) if x)
            ms_part = f" [{ms}]" if ms else ""
            lines.append(f"{tg['name']}: {state_tag}{ms_part}" + (f" ({tg['detail']})" if tg["detail"] else ""))
    worst = max(lights.values(), key=RANK.get) if lights else "off"
    tip = "\n".join(lines).replace('"', "'")
    for s in sessions:
        s.pop("first", None)
    closed = []
    for ts, sid, rec in closed_recs:
        agent = rec.get("agent") or sid.split("-", 1)[0]
        closed.append("\t".join(_clean(x) for x in [tags.get(agent, "?"), sid,
                      f"{_name(agent)} {rec.get('where', '')} - closed {_ago(int(now - ts))} ago"]))
    return {"dotstr": ",".join(dots), "rows": "\n".join(rows), "closed": "\n".join(closed),
            "usage_rows": "\n".join(usage_rows), "usage": usage_entries,
            "toggle_rows": "\n".join(toggle_rows), "toggles": toggle_entries,
            "lights": lights, "light": worst, "tip": tip, "sessions": sessions, "ts": int(now)}


# ---------- close ----------
def close_session(sid: str) -> tuple:
    """-> (http code, result dict). Ends one live terminal session that our hooks recorded."""
    if not ID_RE.match(sid or ""):
        return 400, {"ok": False, "error": "bad id"}
    path = os.path.join(STATE_DIR, sid + ".json")
    try:
        with open(path) as f:
            rec = json.load(f)
    except Exception:
        return 404, {"ok": False, "error": "no such session (already closed?)"}
    if rec.get("term") is False:
        return 403, {"ok": False, "error": "not a terminal session"}
    if not _alive(rec):
        _archive(path, rec, time.time())
        return 200, {"ok": True, "how": "already gone"}
    pid = int(rec["pid"])
    tab = _tab(rec)
    how = ""
    if tab["kind"] == "tmux" and tab.get("pane_is_agent") and tab.get("pane"):
        # the pane runs nothing but the agent: kill the pane, and its tmux session ends with it
        r = subprocess.run(["tmux", "kill-pane", "-t", tab["pane"]], capture_output=True, text=True, timeout=5)
        if r.returncode == 0:
            how = f"tmux kill-pane {tab['pane']} ({tab['tmux']})"
    if not how:
        try:
            os.kill(pid, signal.SIGTERM)
            how = f"SIGTERM pid {pid}"
        except ProcessLookupError:
            how = "already gone"
    for _ in range(30):
        if not _alive(rec):
            break
        time.sleep(0.1)
    else:
        try:
            os.kill(pid, signal.SIGKILL)
            how += " + SIGKILL"
        except ProcessLookupError:
            pass
        time.sleep(0.3)
    gone = not _alive(rec)
    if gone:
        _archive(path, rec, time.time())
    _cache["tmux_t"] = 0.0
    _cache["agy_t"] = 0.0
    print(f"close {sid}: {how} -> {'gone' if gone else 'STILL ALIVE'}", file=sys.stderr, flush=True)
    return (200 if gone else 500), {"ok": gone, "how": how, "id": sid}


def load_token() -> str:
    """The shared secret the pill must send. Created on first start (32 random bytes, hex, mode 600)."""
    env = os.environ.get("AGENT_LIGHTS_TOKEN", "").strip()
    if env:
        return env
    try:
        with open(TOKEN_FILE) as f:
            tok = f.read().strip()
        if len(tok) >= 16:
            return tok
    except FileNotFoundError:
        pass
    os.makedirs(os.path.dirname(TOKEN_FILE), exist_ok=True)
    tok = secrets.token_hex(32)
    fd = os.open(TOKEN_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(tok + "\n")
    print(f"agent-lights: new token written to {TOKEN_FILE}", file=sys.stderr, flush=True)
    return tok


TOKEN = ""
# who polls /status, one entry per source address + pill version (so an old and a new pill on one PC show apart):
# {"from", "pill": version header, "ok": token accepted, "sent": a token header came, "last": ts, "polls": n}
# (in memory; "is my pill even checking in?" = the "pills" list in /status)
PILLS = {}
PILLS_KEEP_S = 24 * 3600


def _seen(addr: str, pill: str, ok: bool, sent_token: bool) -> None:
    now = time.time()
    pill = re.sub(r"[^\w.+-]", "", pill)[:32]
    p = PILLS.setdefault((addr, pill), {"from": addr, "pill": pill, "polls": 0})
    p.update(ok=ok, sent=sent_token, last=now, polls=p["polls"] + 1)
    for k in [k for k, v in PILLS.items() if now - v["last"] > PILLS_KEEP_S]:
        PILLS.pop(k, None)


def _pills() -> list:
    now = time.time()
    return [{"from": v["from"], "pill": v["pill"] or "(no version: older pill or curl)",
             "token": "ok" if v["ok"] else "wrong" if v["sent"] else "none sent",
             "seen_s_ago": int(now - v["last"]), "polls": v["polls"]}
            for v in sorted(PILLS.values(), key=lambda v: -v["last"])]


class SafeThreadingHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True
    request_queue_size = 32

    def __init__(self, server_address, RequestHandlerClass, max_concurrent: int = 32):
        self._conn_sem = threading.Semaphore(max_concurrent)
        super().__init__(server_address, RequestHandlerClass)

    def process_request_thread(self, request, client_address):
        if not self._conn_sem.acquire(timeout=2.0):
            try:
                request.sendall(b"HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            except Exception:
                pass
            try:
                self.close_request(request)
            except Exception:
                pass
            return
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._conn_sem.release()


class Handler(BaseHTTPRequestHandler):
    timeout = 10
    def _send(self, code: int, obj) -> None:
        body = obj if isinstance(obj, bytes) else json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _allowed(self) -> bool:
        """Private source address AND the right token. A web page can't send the custom header
        cross-site (no CORS here), and a stranger on the LAN doesn't know the token."""
        try:
            ip = ipaddress.ip_address(self.client_address[0].split("%")[0])
            if ip.version == 6 and ip.ipv4_mapped:
                ip = ip.ipv4_mapped
            local = any(ip in n for n in ALLOWED_NETS)
        except ValueError:
            local = False
        sent = self.headers.get("X-Agent-Lights-Token", "")
        return local and bool(TOKEN) and hmac.compare_digest(sent.encode(), TOKEN.encode())

    def do_GET(self):
        path = self.path.split("?")[0]
        if path in ("/status", "/"):
            ok = self._allowed()
            _seen(self.client_address[0], self.headers.get("X-Agent-Lights-Pill", ""), ok,
                  "X-Agent-Lights-Token" in self.headers)
            if not ok:
                return self._send(403, {"ok": False, "error": "forbidden: wrong or missing token"})
            snap = snapshot()
            snap["pills"] = _pills()
            self._send(200, snap)
        elif path == "/health":
            self._send(200, b'{"ok":true}')
        else:
            self._send(404, b'{"error":"not found"}')

    def do_POST(self):
        u = urlsplit(self.path)
        if u.path not in ("/close", "/toggle"):
            return self._send(404, {"error": "not found"})
        if not self._allowed():
            return self._send(403, {"ok": False, "error": "forbidden: wrong or missing token"})
        try:
            n = max(0, min(int(self.headers.get("Content-Length") or 0), 4096))
        except ValueError:
            return self._send(400, {"ok": False, "error": "bad content-length"})
        raw = self.rfile.read(n).decode("utf-8", "replace") if n else ""
        q = parse_qs(raw) if raw and not raw.lstrip().startswith("{") else {}
        qp = parse_qs(u.query)
        body_json = {}
        if raw.lstrip().startswith("{"):
            try:
                body_json = json.loads(raw)
                if not isinstance(body_json, dict):
                    body_json = {}
            except Exception:
                body_json = {}
        sid = str(body_json.get("id") or (q.get("id") or qp.get("id") or [""])[0])
        if u.path == "/toggle":
            action = str(body_json.get("action") or (q.get("action") or qp.get("action") or ["toggle"])[0])
            code, res = run_toggle(sid, action)
            return self._send(code, res)
        code, res = close_session(sid)
        self._send(code, res)

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    os.makedirs(STATE_DIR, exist_ok=True)
    TOKEN = load_token()
    srv = SafeThreadingHTTPServer((BIND, PORT), Handler)
    print(f"agent-lights status on {BIND}:{PORT}", file=sys.stderr, flush=True)
    srv.serve_forever()
