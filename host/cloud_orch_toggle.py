#!/usr/bin/env python3
"""Agent Lights — Cloud Orchestrator toggle & local AI health monitor.

Stdlib-only. Works on Linux / macOS / Windows(WSL). Any orchestrator.
Config: $AGENT_LIGHTS_CLOUD_ORCH_CONFIG or ~/.config/agent-lights/cloud-orch.json
"""
import concurrent.futures
import json
import os
import re
import socket
import sys
import urllib.request
import urllib.error

CONFIG_ENV = "AGENT_LIGHTS_CLOUD_ORCH_CONFIG"
URL_ENV = "LOCAL_AI_URL"
STEP, MIN_L, MAX_L, STD_L = 10, 10, 90, 60
PROBE_TIMEOUT = 0.45
EP_TIMEOUT = 1.0

LEVEL_NAMES = {
    10: "Minimal", 20: "Light", 30: "Moderate", 40: "Balanced", 50: "Plus",
    60: "Standard", 70: "Saver", 80: "Heavy Saver", 90: "Max Saver",
}
LEVEL_HINTS = {
    10: "delegate almost everything to cloud; local AI idle",
    20: "cloud-first; local AI only for tiny offline tasks",
    30: "cloud primary; local AI for low-risk drafts",
    40: "balanced split; route by task size and privacy",
    50: "slightly local-leaning; batch small jobs locally",
    60: "standard mix; local AI handles routine work",
    70: "local-first; cloud only for hard escalations",
    80: "local-heavy; cloud reserved for critical calls",
    90: "max local; cloud only when local is down",
}

COMMON_PORTS = [8888, 11434, 1234, 8000, 8080, 1337, 11435]


def config_path():
    p = os.environ.get(CONFIG_ENV)
    if p:
        return os.path.expanduser(p)
    home = os.path.expanduser("~")
    return os.path.join(home, ".config", "agent-lights", "cloud-orch.json")


def load_state():
    path = config_path()
    st = {
        "on": True, "level": STD_L, "last_on_level": STD_L,
        "cloud_orch": "", "endpoints": [], "model": "auto",
        "spec_override": "", "min_healthy": 0,
    }
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict):
            st.update({k: data[k] for k in st if k in data})
    except Exception:
        pass
    st["on"] = bool(st.get("on", True))
    try:
        st["level"] = int(st.get("level", STD_L))
    except Exception:
        st["level"] = STD_L
    try:
        st["last_on_level"] = int(st.get("last_on_level", STD_L))
    except Exception:
        st["last_on_level"] = STD_L
    if not st["on"]:
        st["level"] = 0
    st["level"] = max(MIN_L, min(MAX_L, st["level"])) if st["on"] else 0
    st["last_on_level"] = max(MIN_L, min(MAX_L, st["last_on_level"]))
    if not isinstance(st.get("endpoints"), list):
        st["endpoints"] = []
    st["endpoints"] = [str(u) for u in st["endpoints"] if str(u).strip()]
    st["model"] = str(st.get("model") or "auto")
    st["cloud_orch"] = str(st.get("cloud_orch") or "")
    st["spec_override"] = str(st.get("spec_override") or "")
    try:
        st["min_healthy"] = int(st.get("min_healthy") or 0)
    except Exception:
        st["min_healthy"] = 0
    return st


def save_state(st):
    path = config_path()
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(st, f, indent=2, sort_keys=True)
        f.write("\n")
    os.replace(tmp, path)


def env_urls():
    raw = os.environ.get(URL_ENV, "").strip()
    if not raw:
        return []
    return [u.strip().rstrip("/") for u in raw.split(",") if u.strip()]


def port_open(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=PROBE_TIMEOUT):
            return True
    except Exception:
        return False


def discover_endpoints_probed():
    """Probe common local ports once, returning (urls, probed_results) without double-probing."""
    eps = env_urls()
    if eps:
        return eps, probe_all(eps)
    found_u, found_p = [], []
    loaded_u, loaded_p = [], []
    for port in COMMON_PORTS:
        if port_open(port):
            url = "http://127.0.0.1:%d" % port
            ep = probe_endpoint(url)
            if ep.get("recognized"):
                found_u.append(url)
                found_p.append(ep)
                if ep.get("models"):
                    loaded_u.append(url)
                    loaded_p.append(ep)
    if loaded_u:
        return loaded_u, loaded_p
    return found_u, found_p


def discover_endpoints():
    urls, _ = discover_endpoints_probed()
    return urls


def http_json(url, timeout=EP_TIMEOUT):
    req = urllib.request.Request(url, headers={"Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            body = r.read(65536).decode("utf-8", "replace")
            return r.status, json.loads(body) if body.strip() else {}
    except urllib.error.HTTPError as e:
        return e.code, {}
    except Exception:
        return 0, {}


def strip_v1(url):
    return re.sub(r"/v1/?$", "", url.rstrip("/"))


def _fmt_ctx_int(n):
    try:
        v = int(n)
    except (TypeError, ValueError):
        return ""
    if v <= 0:
        return ""
    if v >= 1000000:
        m = v / 1048576.0 if (v % 1048576 == 0 or abs(v - 1048576) < 4096) else v / 1000000.0
        return ("%dM" % round(m)) if abs(m - round(m)) < 0.1 else ("%.1fM" % m)
    if v >= 1024:
        k = v / 1024.0 if v % 1024 == 0 else v / 1000.0
        return "%dK" % round(k)
    return str(v)


def probe_endpoint(url):
    """Return dict: url, recognized, healthy, degraded, models, active, health_flag, kind, ctx, quant, params, device."""
    out = {
        "url": url, "recognized": False, "healthy": False, "degraded": False,
        "models": [], "active": "", "health_flag": "", "kind": "openai",
        "ctx": 0, "quant": "", "params": "", "device": "", "vram_gb": 0,
    }
    base = url.rstrip("/")
    root = strip_v1(base)
    # Try OpenAI-compatible (/v1/models) first so TensorFold/vLLM/LM Studio/llama.cpp get full ctx & /health
    models_url = base + "/models" if base.endswith("/v1") else base + "/v1/models"
    st, data = http_json(models_url)
    if st == 200 and isinstance(data, dict) and isinstance(data.get("data"), list):
        out["recognized"] = True
        ids = []
        first_meta = None
        for m in data.get("data") or []:
            if isinstance(m, dict) and m.get("id"):
                ids.append(str(m["id"]))
                if first_meta is None:
                    first_meta = m
        out["models"] = ids
        out["active"] = ids[0] if ids else ""
        if isinstance(first_meta, dict):
            ctx = first_meta.get("max_model_len") or first_meta.get("context_length") or 0
            try:
                out["ctx"] = int(ctx)
            except (TypeError, ValueError):
                out["ctx"] = 0
        # Optional /health on root (TensorFold, vLLM, llama.cpp, SGLang)
        hst, hdata = http_json(root + "/health")
        if hst == 503:
            out["health_flag"] = "warming"
        elif hst == 200 and isinstance(hdata, dict):
            if hdata.get("device"):
                out["device"] = str(hdata.get("device"))
            if hdata.get("warming") is True:
                out["health_flag"] = "warming"
            elif str(hdata.get("status", "")).lower() in ("loading", "warming", "degraded", "unhealthy", "error", "partial"):
                out["health_flag"] = str(hdata.get("status")).lower()
        # If OpenAI response lacked ctx/quant (e.g. Ollama serving /v1/models), enrich from /api/ps
        if not out["ctx"] and not out["device"]:
            ost, ps = http_json(root + "/api/ps")
            if ost == 200 and isinstance(ps, dict) and isinstance(ps.get("models"), list):
                out["kind"] = "ollama"
                ps_models = []
                for m in ps.get("models") or []:
                    if isinstance(m, dict) and m.get("name"):
                        ps_models.append(str(m["name"]))
                        if len(ps_models) == 1:
                            det = m.get("details") if isinstance(m.get("details"), dict) else {}
                            out["params"] = str(det.get("parameter_size") or "")
                            out["quant"] = str(det.get("quantization_level") or "")
                            out["ctx"] = int(m.get("context_length") or 0)
                            vram = m.get("size_vram") or 0
                            if isinstance(vram, (int, float)) and vram > 0:
                                out["vram_gb"] = max(1, int(round(vram / (1024 ** 3))))
                if ps_models:
                    out["models"] = ps_models
                    out["active"] = ps_models[0]
        out["degraded"] = bool(out["models"]) and bool(out["health_flag"])
        out["healthy"] = bool(out["models"]) and not out["health_flag"]
        return out
    # Fallback: Ollama-only (/api/ps) — ONLY if host answered HTTP (st > 0); skip on timeout/unreachable (st == 0)
    if st == 0:
        return out
    ost, ps = http_json(root + "/api/ps")
    if ost == 200 and isinstance(ps, dict) and isinstance(ps.get("models"), list):
        out["recognized"] = True
        out["kind"] = "ollama"
        models = []
        for m in ps.get("models") or []:
            if isinstance(m, dict) and m.get("name"):
                models.append(str(m["name"]))
                if not out["active"]:
                    det = m.get("details") if isinstance(m.get("details"), dict) else {}
                    out["params"] = str(det.get("parameter_size") or "")
                    out["quant"] = str(det.get("quantization_level") or "")
                    out["ctx"] = int(m.get("context_length") or 0)
                    vram = m.get("size_vram") or 0
                    if isinstance(vram, (int, float)) and vram > 0:
                        out["vram_gb"] = max(1, int(round(vram / (1024 ** 3))))
        out["models"] = models
        out["active"] = models[0] if models else ""
        out["healthy"] = bool(models)
        return out
    return out


QUANT_RE = re.compile(
    r"(?:^|[-_/\s:])(EXL3|EXL2|NVFP4|FP4|FP8|BF16|FP16|AWQ|GPTQ|Q4_K_M|Q5_K_M|Q6_K|Q8_0|Q8|Q4|Q6|MLX|INT4|INT8)(?:$|[-_/\s:])", re.I)
CTX_RE = re.compile(r"-(\d+)([KMB])(?:-|$)", re.I)
PARAM_RE = re.compile(r"(?:^|[-_/\s:])(\d+(?:\.\d+)?)\s*[bB](?:$|[-_/\s:])")


def short_model(mid):
    """Compact pill name, <=18 chars."""
    if not mid:
        return ""
    s = mid.split("/")[-1]
    if ":" in s:
        base_n, tag_n = s.split(":", 1)
        pm_tag = PARAM_RE.search(tag_n)
        s = base_n + ("-" + pm_tag.group(1) + "B" if pm_tag else "")
    m = re.match(r"(?i)(deepseek)[-_v]*(\d+(?:\.\d+)?)", s)
    if m:
        s = "DS-V" + m.group(2)
    else:
        m = re.match(r"(?i)(qwen)[-_]?(\d+(?:\.\d+)?)", s)
        if m:
            s = m.group(1).capitalize() + "-" + m.group(2)
        else:
            m = re.match(r"(?i)(llama)[-_]?(\d+(?:\.\d+)?)", s)
            if m:
                s = "Llama-" + m.group(2)
            else:
                m = re.match(r"(?i)(glm)[-_]?(\d+(?:\.\d+)?)", s)
                if m:
                    s = m.group(1).upper() + "-" + m.group(2)
                else:
                    m = re.match(r"(?i)(mistral|mixtral|phi|gemma|ergo|inkling)[-_]?(\d+(?:\.\d+)?)", s)
                    if m:
                        s = m.group(1).capitalize() + "-" + m.group(2)
    pm = PARAM_RE.search(mid)
    if pm and not re.search(r"\d+(?:\.\d+)?B\b", s, re.I):
        p = pm.group(1).rstrip("0").rstrip(".")
        s += "-" + p + "B"
    return (s[:18]) or (mid[:18])


def fmt_ctx(n, unit):
    n = n.rstrip(".")
    if unit.upper() == "M":
        return n + "M"
    if unit.upper() == "K":
        return n + "K"
    return n + unit


def compact_spec(mid, ep, st):
    if st.get("spec_override"):
        return st["spec_override"][:22]
    parts = []
    # Quantization
    q = (ep.get("quant") or "").upper()
    if not q:
        qm = QUANT_RE.search(mid or "")
        if qm:
            q = qm.group(1).upper()
    if q:
        parts.append(q)
    # Parameter size (if not already in short_model)
    p = (ep.get("params") or "").upper()
    if p and p not in " ".join(parts):
        parts.append(p)
    # Context window
    ctx_s = _fmt_ctx_int(ep.get("ctx"))
    if not ctx_s:
        cm = CTX_RE.search(mid or "")
        if cm:
            ctx_s = fmt_ctx(cm.group(1), cm.group(2))
    if ctx_s:
        parts.append(ctx_s)
    # Hardware / VRAM / cluster
    if len(parts) < 3:
        if ep.get("vram_gb"):
            parts.append("%dG" % ep["vram_gb"])
        elif ep.get("device"):
            dev = ep["device"].replace("NVIDIA ", "").replace("GeForce ", "").strip()
            parts.append(dev[:8])
        elif st.get("endpoints") and len(st["endpoints"]) > 1:
            parts.append("%dx" % len(st["endpoints"]))
    return " ".join(parts)[:22] if parts else "local"


def probe_all(urls):
    if not urls:
        return []
    def _one(u):
        try:
            return probe_endpoint(u)
        except Exception:
            return {"url": u, "recognized": False, "healthy": False, "degraded": False,
                    "models": [], "active": "", "health_flag": "", "kind": "?",
                    "ctx": 0, "quant": "", "params": "", "device": "", "vram_gb": 0}
    if len(urls) == 1:
        return [_one(urls[0])]
    with concurrent.futures.ThreadPoolExecutor(max_workers=min(4, len(urls))) as ex:
        return list(ex.map(_one, urls))


def compute_status(st):
    explicit = bool(st["endpoints"] or env_urls())
    if st["endpoints"]:
        urls = st["endpoints"]
        eps = probe_all(urls)
    else:
        urls, eps = discover_endpoints_probed()
    total = len(urls)
    healthy = [e for e in eps if e["healthy"]]
    degraded = [e for e in eps if e["degraded"]]
    alive_eps = healthy + degraded
    hcount = len(healthy)
    target = st["model"]
    primary = alive_eps[0] if alive_eps else {}
    active = primary.get("active", "")
    loaded = primary.get("models", [])
    flag = primary.get("health_flag", "")
    if st["min_healthy"] > 0:
        expected = st["min_healthy"]
    elif explicit and total > 1:
        expected = total
    else:
        expected = 1

    if total == 0 or len(alive_eps) == 0:
        health = "down"
    elif hcount < expected or degraded or flag or (target != "auto" and active and target not in loaded):
        health = "partial"
    else:
        health = "ok"

    ready = health == "ok"
    spec = compact_spec(active, primary, st) if primary else ""
    pill = short_model(active) if active else ""
    orch_prefix = (st["cloud_orch"] + " -> ") if st.get("cloud_orch") else ""
    if health == "down":
        detail = "%sLocal AI DOWN (%d/%d endpoints up)" % (orch_prefix, hcount, total)
    elif health == "partial":
        why = []
        if hcount < expected:
            why.append("%d/%d endpoints healthy" % (hcount, expected))
        if flag:
            why.append("status: %s" % flag)
        elif degraded:
            deg_flags = [e.get("health_flag") or "degraded" for e in degraded]
            why.append("%d degraded (%s)" % (len(degraded), ", ".join(deg_flags)))
        if target != "auto" and active and target not in loaded:
            why.append("serving %s instead of %s" % (active, target))
        if not why:
            why.append("degraded")
        detail = "%sLocal AI PARTIAL: %s" % (orch_prefix, "; ".join(why))
    else:
        lvl_name = LEVEL_NAMES.get(st["level"], "Standard")
        if st["on"]:
            detail = "%d%% %s | %s%s (%s) on %s" % (
                st["level"], lvl_name, orch_prefix, active or "local", spec or "local", primary.get("url", ""))
        else:
            detail = "OFF (click to restore %d%%) | %s (%s)" % (
                st["last_on_level"], active or "local", spec or "local")
    return {
        "on": st["on"], "ready": ready, "health": health,
        "model": pill, "active_model": active, "spec": spec,
        "healthy_endpoints": hcount, "total_endpoints": total,
        "cloud_orch": st["cloud_orch"], "level": st["level"] if st["on"] else 0,
        "last_on_level": st["last_on_level"],
        "step": STEP, "min": MIN_L, "max": MAX_L, "standard": STD_L,
        "level_name": LEVEL_NAMES.get(st["level"] if st["on"] else 0, ""),
        "detail": detail,
    }


def emit(st):
    print(json.dumps(compute_status(st)))


def clamp_level(n):
    return max(MIN_L, min(MAX_L, int(n)))


def ensure_agent_lights_config_registered():
    """Ensure ~/.config/agent-lights/config.json has a cloud-orch toggle entry (without overwriting custom toggles)."""
    al_cfg_path = os.environ.get("AGENT_LIGHTS_CONFIG") or os.path.expanduser("~/.config/agent-lights/config.json")
    try:
        with open(al_cfg_path) as f:
            cfg = json.load(f)
        if not isinstance(cfg, dict):
            cfg = {}
    except (OSError, ValueError):
        cfg = {}
    toggles = cfg.get("toggles")
    if isinstance(toggles, list) and any(isinstance(t, dict) and t.get("id") == "cloud-orch" for t in toggles):
        return
    cmd_path = os.path.expanduser("~/.local/bin/agent-lights-orch")
    if not os.path.exists(cmd_path):
        cmd_path = os.path.abspath(__file__)
    entry = {
        "id": "cloud-orch",
        "label": "Cloud Orch",
        "name": "Cloud Orchestrator",
        "cmd": cmd_path,
    }
    if not isinstance(toggles, list):
        cfg["toggles"] = [entry]
    else:
        cfg["toggles"] = list(toggles) + [entry]
    parent = os.path.dirname(al_cfg_path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    tmp = al_cfg_path + ".tmp.%d" % os.getpid()
    with open(tmp, "w") as f:
        json.dump(cfg, f, indent=2)
    os.replace(tmp, al_cfg_path)


def main(argv):
    st = load_state()
    cmd = argv[0] if argv else "status"

    if cmd == "detect":
        print(json.dumps({"endpoints": discover_endpoints()}))
        return 0

    if cmd == "configure":
        i = 1
        while i < len(argv):
            a = argv[i]
            if a == "--url" and i + 1 < len(argv):
                st["endpoints"] = [u.strip().rstrip("/") for u in argv[i + 1].split(",") if u.strip()]
                i += 2
            elif a == "--model" and i + 1 < len(argv):
                st["model"] = argv[i + 1]
                i += 2
            elif a == "--orch" and i + 1 < len(argv):
                st["cloud_orch"] = argv[i + 1]
                i += 2
            elif a == "--spec" and i + 1 < len(argv):
                st["spec_override"] = argv[i + 1]
                i += 2
            else:
                i += 1
        save_state(st)
        try:
            ensure_agent_lights_config_registered()
        except OSError:
            pass
        emit(st)
        return 0

    if cmd == "status":
        emit(st)
        return 0

    if cmd == "on":
        st["on"] = True
        st["level"] = st["last_on_level"]
    elif cmd == "off":
        st["on"] = False
        st["level"] = 0
    elif cmd == "toggle":
        if st["on"]:
            st["on"] = False
            st["level"] = 0
        else:
            st["on"] = True
            st["level"] = st["last_on_level"]
    elif cmd == "up":
        st["on"] = True
        base = st["level"] if st["level"] > 0 else st["last_on_level"]
        st["level"] = clamp_level(base + STEP)
        st["last_on_level"] = st["level"]
    elif cmd == "down":
        st["on"] = True
        base = st["level"] if st["level"] > 0 else st["last_on_level"]
        st["level"] = clamp_level(base - STEP)
        st["last_on_level"] = st["level"]
    elif cmd == "standard":
        st["on"] = True
        st["level"] = STD_L
        st["last_on_level"] = STD_L
    elif cmd == "set" and len(argv) > 1:
        try:
            n = int(argv[1])
        except ValueError:
            print(json.dumps({"error": "set requires integer"}))
            return 1
        if n <= 0:
            st["on"] = False
            st["level"] = 0
        else:
            st["on"] = True
            st["level"] = clamp_level(n)
            st["last_on_level"] = st["level"]
    elif cmd.isdigit():
        n = int(cmd)
        if n == 0:
            st["on"] = False
            st["level"] = 0
        elif MIN_L <= n <= MAX_L:
            st["on"] = True
            st["level"] = n
            st["last_on_level"] = n
        else:
            print(json.dumps({"error": "level must be 0 or 10..90"}))
            return 1
    else:
        print(json.dumps({"error": "unknown action", "action": cmd}))
        return 1

    save_state(st)
    emit(st)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception as e:
        print(json.dumps({"error": str(e)}))
        sys.exit(1)