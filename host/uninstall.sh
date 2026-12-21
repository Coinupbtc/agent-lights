#!/usr/bin/env bash
# Removes everything host/install.sh added. Your other hooks and settings stay. Backs up settings.json first.
# Keeps ~/.config/agent-lights/ (token + config.json; delete it yourself if you're done for good).
set -euo pipefail
STAMP="$(date +%Y%m%d-%H%M%S)"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"

if [ "$(uname -s 2>/dev/null || true)" = "Darwin" ]; then
  PLIST="$HOME/Library/LaunchAgents/com.agent-lights.server.plist"
  launchctl bootout "gui/$(id -u)/com.agent-lights.server" >/dev/null 2>&1 \
    || launchctl unload "$PLIST" >/dev/null 2>&1 || true
  rm -f "$PLIST"
elif systemctl --user show-environment >/dev/null 2>&1; then
  systemctl --user disable --now agent-lights.service >/dev/null 2>&1 || true
  rm -f "$UNIT_DIR/agent-lights.service" "$UNIT_DIR/agent-lights-fail.service"
  systemctl --user daemon-reload >/dev/null 2>&1 || true
else
  rm -f "$UNIT_DIR/agent-lights.service" "$UNIT_DIR/agent-lights-fail.service"
fi
echo "status server: stopped and removed"

# take our hook out of an agent's JSON hooks file (backed up first); everything else in it stays
strip_hooks() {
  local file="$1" label="$2"
  [ -f "$file" ] || return 0
  cp -a "$file" "$file.bak-agent-lights-$STAMP"
  python3 - "$file" "$label" <<'PY'
import json, sys
path, label = sys.argv[1], sys.argv[2]
with open(path) as f:
    d = json.load(f)
n = 0
def ours(h):
    return "/host/status_hook.py --agent " in h.get("command", "")
for ev, groups in list(d.get("hooks", {}).items()):
    keep = []
    for g in groups:
        if "hooks" in g:            # Claude Code / Codex: groups of hooks
            inner = [h for h in g["hooks"] if not ours(h)]
            n += len(g["hooks"]) - len(inner)
            if inner:
                keep.append(dict(g, hooks=inner))
        elif ours(g):               # Cursor: plain list of hooks
            n += 1
        else:
            keep.append(g)
    if keep:
        d["hooks"][ev] = keep
    else:
        del d["hooks"][ev]
sl = d.get("statusLine")
if isinstance(sl, dict) and "/host/claude_statusline.py" in str(sl.get("command", "")):
    del d["statusLine"]
with open(path, "w") as f:
    json.dump(d, f, indent=2)
print(f"{label}: removed {n} hook entries")
PY
}
strip_hooks "$HOME/.claude/settings.json" "Claude Code"
strip_hooks "${CODEX_HOME:-$HOME/.codex}/hooks.json" "Codex"
strip_hooks "$HOME/.cursor/hooks.json" "Cursor CLI"

if [ -f "$HOME/.gemini/config/hooks.json" ]; then
  cp -a "$HOME/.gemini/config/hooks.json" "$HOME/.gemini/config/hooks.json.bak-agent-lights-$STAMP"
  python3 - "$HOME/.gemini/config/hooks.json" <<'PY'
import json, sys
path = sys.argv[1]
with open(path) as f:
    d = json.load(f)
if "agent-lights" in d:
    del d["agent-lights"]
    with open(path, "w") as f:
        json.dump(d, f, indent=2)
    print("Antigravity: removed agent-lights hook block")
else:
    print("Antigravity: no agent-lights hook block found")
PY
fi

rm -f "$HOME/.grok/hooks/agent-lights.json" && echo "Grok: hooks file removed"

if command -v hermes >/dev/null 2>&1; then
  for d in "${HERMES_HOME:-$HOME/.hermes}" "$HOME"/.hermes/profiles/*; do
    if [ -L "$d/plugins/agent-lights" ]; then
      p="$(basename "$d")"; HP=(); [ "$d" != "$HOME/.hermes" ] && [ "$d" != "${HERMES_HOME:-}" ] && HP=(-p "$p")
      hermes ${HP[@]+"${HP[@]}"} plugins disable agent-lights >/dev/null 2>&1 || true
      rm -f "$d/plugins/agent-lights"
      echo "Hermes: plugin removed from $d"
    fi
  done
fi

rm -f "$HOME/.local/bin/agent-lights-open" "$HOME/.local/bin/agent-lights-tui" "$HOME/.local/bin/agent-lights-orch"
if [ -L "$HOME/.local/bin/lights" ] && [[ "$(readlink "$HOME/.local/bin/lights" 2>/dev/null || true)" == *agent_lights_tui.py ]]; then
  rm -f "$HOME/.local/bin/lights"
fi
if [ -f "$HOME/.tmux.conf" ] && grep -q "agent-lights-bar" "$HOME/.tmux.conf" 2>/dev/null; then
  echo "tmux bar: remove the '# >>> agent-lights-bar >>>' block from ~/.tmux.conf (or run agent_lights_tui.py --tmux-off)"
fi
echo "Done. Session records are in ~/.local/state/agent-lights/ (safe to delete)."
