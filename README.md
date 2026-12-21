# Agent Lights

**A tiny always-on-top pill that shows what your AI coding agents are doing.** Watch a movie, play a game or
browse the web. One glance tells you when an agent finishes or needs you. Click the pill and your terminal comes up.

![Agent Lights: a small pill of colored dots in the corner of the screen, over a movie, a game and a browser](docs/agent-lights.png)

One dot per agent session running in a terminal tab. Two Claude tabs = two Claude dots. Works with:

| Agent | 🟡 working | 🟢 done | 🔴 needs you |
|---|---|---|---|
| [Antigravity CLI (`agy`)](https://antigravity.google) | ✓ | ✓ (also after Esc) | questions (`ask_question`) and errors |
| [Claude Code](https://docs.claude.com/en/docs/claude-code) | ✓ | ✓ (also after Esc) | permission prompts and questions |
| [Codex CLI](https://github.com/openai/codex) | ✓ | ✓ (also after Esc) | approval prompts |
| [Cursor CLI](https://cursor.com/cli) | ✓ | ✓ (also after Esc) | – (Cursor has no hook for its approval prompt yet) |
| Grok CLI | ✓ | ✓ | permission prompts |
| [Hermes Agent](https://github.com/NousResearch/hermes-agent) | ✓ | ✓ | questions |
| anything else | one command from its hooks: [Any other agent](#any-other-agent) | | |

Each agent's dots get a short tag: its first letter, or two letters when two of your agents share one. Claude
alone is **C**; Claude, Codex and Cursor together are **CL**, **CX** and **CU**. Hover the pill to see which is which.

| Dot | Meaning |
|---|---|
| 🟢 green | finished, your turn (also after you press Esc) |
| 🟢 with a 🟡 yellow center | main session is ready, but one or more subagents are still working (automatic for Antigravity subagents and Claude Code `SubagentStart`/`SubagentStop`) |
| 🟡 yellow | working |
| 🔴 red, blinking | needs you: a permission prompt or a question, a macOS system "Allow" / approval popup blocking a running agent, or the last turn errored |
| ◯ grey ring | no session of that agent |
| ◯ hollow colored ring | still running in tmux, but no window shows it (the tab closed or ssh dropped) |
| red pill edge | can't reach the agent machine |

- **Click** = show your terminal (a normal Windows Terminal window with tabs) on top, **without taking the
  keyboard**: your game or movie keeps focus, so its sound keeps playing. Click into the terminal to type. Click the
  pill again to tuck it away, and the keyboard goes back to your game.
- **Hover** = opens a click-through **Neon Glass HUD** card below the pill (zero focus steal over games) showing the colored status badge, agent & folder details, usage bars, or a live overview of all sessions.
- **Dot shortcuts** = **Shift + Click** a dot to jump straight into that session; **Middle-click** a dot to close it in one click.
- **Drag** = move it. Default position sits to the left of Windows' Minimize/Maximize/Close buttons so it never blocks closing windows. The pill itself never takes focus from your game or video.
- **Right-click** = right-clicking directly on a dot puts **1-click Open** and **1-click Close** for that dot right at the top:
  - **Open**: attach that session in a new tab. A session in a plain tab can be moved: it's stopped there and resumed here.
  - **Close / Quick close**: end that agent in one click (chats are always saved; Reopen brings them back).
  - **Close all with no window**: clear the hollow rings.
  - **Close terminal window**: cleanly dismiss the Agent Lights terminal window.
  - **Reopen a closed session**: the last 10 from the past day. It runs the agent's own resume command
    (`agy --resume`, `claude --resume`, `codex resume`, `agent --resume`, ...) inside tmux.
  - **Terminal transparency & scale**: make your Windows Terminal / PowerShell overlay semi-transparent (`15%`–`100%`) so you can see your game or video right through it, and scale the terminal window size (`35%`–`100%` of screen or keep manual size) with presets or live sliders. `Ctrl + Mouse Wheel` over the pill adjusts terminal transparency live; `Shift + Mouse Wheel` scales the terminal window.
  - **Usage battery % (active services only)**: shows compact 5-hour and weekly battery gauges on the right side of the pill whenever you have an active Antigravity or Claude Code session (hidden automatically when that service has no open tab). Hover the battery meters for reset timers, model group breakdowns, and AI credits; toggle anytime under **Pill colors & style → Show usage battery**.
  - **Adjustable toggle chips (e.g. Cloud Orch)**: optional on/off or percentage-level chips on the pill backed by any script on your agent machine (`status`, `on`, `off`, `toggle`, plus optional `up`, `down`, `set <min..max>` and `"level"`/`"step"`/`"standard"`/`"min"`/`"max"`/`"health"`/`"model"`/`"spec"` JSON fields). **Click and hold (0.75 s)** to toggle ON/OFF (prevents accidental clicks, with a live charge-bar sweep); **Mouse Wheel** over an adjustable chip steps its `%` live (e.g. `10%` to `90%` in `10%` steps) with a glowing 5-bar half-step neon equalizer; right-click lists every preset plus Turn OFF/ON. Hide or show anytime under **Pill colors & style → Show on/off buttons**.
  - **Pill colors & style**: choose **Rave Neon** (constant 1.8 Hz flashing red alert + expanding sonar ring + full-pill crimson alert border, orbiting solar-gold comet for working yellow, serene emerald-cyan aurora breath + `yellow → green` completion sparkle burst, acrylic glass sheen, and cached neon bloom sprites) or **Classic**; toggle **Zen auto-dim when calm** (softly fades to 58% when idle/green and snaps to 100% on red, completion burst, or hover); adjust pill scale (`80%`–`175%`), background tint (`0%` clear to `100%` solid, `Alt + Wheel`), tint color, opacity, and border.
- **Mobile / SSH TUI** = a stdlib-only terminal UI (`lights`) plus a live `tmux` status bar for Termius (iOS/Android) and Linux/macOS terminals.

Background agents, cron jobs, headless runs (`claude -p`, `codex exec`) and the Codex or Cursor desktop apps never
get a dot. Only sessions in a terminal you're actually sitting in front of do.

## Quick Install (one command)

**Linux / macOS / WSL / Raspberry Pi** (the machine where your agents run):

```bash
curl -fsSL https://raw.githubusercontent.com/Coinupbtc/agent-lights/main/install.sh | bash
```

**Windows 10/11** (the pill — no ZIP download needed):

```powershell
irm https://raw.githubusercontent.com/Coinupbtc/agent-lights/main/windows/install.ps1 | iex
```

The host installer ends by printing one parameterized line to paste on Windows, with your address and token
already filled in, e.g.:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Server 192.168.1.20 -Token <token> -SshHost you@192.168.1.20
```

Agents and pill on the **same PC** (WSL or Windows)? Use `-Local`:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Local
```

**macOS / Linux / Mobile (Termius on iOS/Android):** run `lights` for the terminal UI, `lights --tmux-on` for the
live `tmux` status bar, and `lights --bar-plain` to print a one-liner for your menu bar (SwiftBar on macOS,
Waybar / Polybar on Linux).

That's it. Prefer to review first? `git clone https://github.com/Coinupbtc/agent-lights.git` and run
`bash host/install.sh` from the folder — the steps below explain what each part does.

## What you need

- **Where the agents run:** Linux, macOS or WSL with Python 3 (`host/proc_compat.py` reads Linux `/proc` directly
  and falls back to `ps`/`lsof` on macOS; a Raspberry Pi or a tiny 8 GB laptop works as well as a multi-GPU
  cluster). A server you ssh into, a desktop, or a VM all work. `tmux` is optional; it powers Open, Reopen and the
  hollow rings.
- **Where you watch:** Windows 10 or 11 with Windows Terminal. It's built into Windows 11; on Windows 10 get it from the Store.
  The pill is plain Windows PowerShell 5.1, so there's nothing to install. On macOS/Linux the `lights` TUI and the
  `tmux` bar cover the same job in any terminal, including Termius on a phone.
- The two can be the same PC (agents in WSL, or Windows-native agents): use `-Local`. WSL is supported; a
  Windows fallback path exists for hosts without WSL.

## Install

**1. On the agent machine** (where you run `agy` / `claude` / `codex` / `cursor` / `grok` / `hermes`):

```bash
git clone https://github.com/Coinupbtc/agent-lights.git ~/agent-lights
bash ~/agent-lights/host/install.sh
```

It hooks into whichever of Antigravity CLI, Claude Code, Codex, Cursor CLI, Grok CLI and Hermes you have. Every config it edits is
backed up first, and your other hooks are left alone. Installed another agent later? Run it again. It also starts a
small status server (`agent-lights.service` on Linux via systemd, a `launchd` LaunchAgent on macOS, port 8777), and
ends by printing one line to paste on Windows, with your address and token filled in.

**Codex:** the next time you start `codex`, it asks you to review the new hooks. Pick **Trust all and continue**.
Codex runs no hook until you do.

**2. On Windows**, either run the one-line `irm ... | iex` command from [Quick Install](#quick-install-one-command),
or download this repo (Code → Download ZIP, then unzip), open PowerShell in that folder, and paste the
line from step 1. It looks like this:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Server 192.168.1.20 -Token <token> -SshHost you@192.168.1.20
```

The pill appears top-right and starts with Windows. For games, use **borderless / windowed fullscreen**: nothing
can draw over exclusive fullscreen.

**Sound while you type:** many games go quiet when another window has the keyboard. The pill and a terminal you
only look at leave your game's sound alone, but typing in the terminal takes the keyboard. To keep the sound then
too, turn on the game's own background-sound option (World of Warcraft: Settings → Audio → **Sound in Background**,
or type `/console Sound_EnableSoundWhenGameIsInBG 1` in chat).

### Optional: keep agents alive when ssh drops

Put this in `~/.bashrc` on the Linux machine. Over ssh, `claude` then runs inside its own tmux session, so a
closed tab or a dropped connection doesn't kill it. The pill shows it as a hollow ring, and **Open** brings it back.

```bash
claude() {
  case " $* " in *" -p "*|*" --print "*|*" --version "*|*" -v "*) command claude "$@"; return ;; esac
  if [ -n "${SSH_TTY:-}" ] && [ -z "${TMUX:-}" ] && [ -t 1 ] && command -v tmux >/dev/null; then
    tmux new-session -s "claude-$(date +%H%M%S)" "$(type -P claude)" "$@"
  else
    command claude "$@"
  fi
}
```

Copy it with `codex`, `agent`, `grok` or `hermes` in place of `claude` for those.

### Mobile / SSH Terminal UI (`lights`)

`host/install.sh` installs `agent-lights-tui` automatically (and `lights` too, if that name isn't already taken).
It's a zero-dependency Python 3 terminal UI (standard library only, no `curses`) that fits narrow phone screens
like Termius — down to `40×12` with the keyboard open — with a persistent top Hero Lights Bar.

- `↑`/`↓` (or `j`/`k`) pick a session; `Enter` opens or resumes it via `agent-lights-open` or `tmux`.
- `x` closes the selected session (with confirmation); `n` starts a new session inside `tmux`.
- `c` views and reopens recently closed sessions.
- `←`/`→`, `+`/`-`, `1`–`9` or `0` control any configured toggle chip (such as Cloud Orch `%`).
- `q` quits.

CLI shortcuts: `lights --once`, `lights --bar`, `lights --tmux-on`, `lights --tmux-off`, plus one-shot toggle
commands like `lights 70`, `lights off` and `lights on`. `--tmux-on` / `--tmux-off` add or remove the optional live
`tmux` status bar. `lights --bar-plain` prints a single plain-text status line for menu bars: point SwiftBar
(macOS), Waybar or Polybar (Linux) at it and your desktop bar shows the same lights.

### Your own tags

`~/.config/agent-lights/config.json` (on the agent machine) lists the agents that get a slot on the pill, in order.
Add `tags` to pick your own (one to three characters):

```json
{
  "agents": ["claude", "codex", "cursor"],
  "tags": {"codex": "X", "cursor": "U"}
}
```

The server rereads it on its own; the pill updates within a couple of seconds. Add `"hide_idle": true` if you want to hide grey rings for agents with no open sessions. On macOS, on-screen system permission/approval popups (`UserNotificationCenter`, `CoreServicesUIAgent`, `SecurityAgent`, `LocalAuthenticationUIAgent`, `CoreAuthUI`, `universalAccessAuthWarn`, `AuthorizationHost`) automatically blink running sessions red (`OS POPUP`) with zero extra permissions; set `"detect_os_popups": false` to disable.

### Optional: 1-click toggle chips (e.g. Cloud Orch)

Add a `toggles` list to `~/.config/agent-lights/config.json` to put 1-click on/off chips right on the pill — handy for toggling a cloud-orchestrator / local-executor bridge, an MCP worker, or any background mode without leaving your game or movie:

```json
{
  "toggles": [
    {
      "id": "cloud-orch",
      "label": "Cloud Orch",
      "name": "Cloud Orchestrator",
      "cmd": "~/bin/toggle-cloud-orch.sh"
    }
  ]
}
```

The command receives `status`, `on`, `off`, or `toggle` as `$1` and prints one JSON line such as `{"on": true, "ready": true, "detail": "Cloud Orch ON"}`.

### Cloud Orch chip & Local AI health alerts

Agent Lights ships a built-in, zero-dependency Cloud Orch toggle: `host/cloud_orch_toggle.py`, installed as
`agent-lights-orch`. It auto-detects any local AI server on your machine or network — Ollama, LM Studio, vLLM,
llama.cpp, TensorFold, Jan, MLX, or custom multi-node URLs — on any size hardware (an 8 GB laptop, a Mac Mini, a
single GPU, or a multi-GPU cluster), and works with any Cloud Orchestrator (Antigravity, Claude Code, Codex,
Cursor, Gemini CLI, Hermes, OpenCode, or your own).

Configure it in one line:

```bash
agent-lights-orch configure --url http://localhost:8000 --orch claude --spec "EXL3 1M TP2"
```

It writes the `cloud-orch` toggle into your Agent Lights config for you. The toggle JSON accepts the optional
fields `health` (`ok` / `partial` / `down`), `model` (the loaded model name) and `spec` (quantization, context
length, tensor-parallel size, or any short spec string).

**Live Model & Spec readout:** when your local AI answers, the Cloud Orch pill chip shows the model and spec right
next to it — e.g. `GLM-5.3 · EXL3 1M TP2` or `Qwen-2.5-7B · Q4_K_M 32K` — and the same line appears in the Hover
HUD, so you always know which model is actually serving your agents.

**Blinking Red Local AI Outage Alert:** if your local AI goes down **partially** (e.g. 1 of 2 endpoints down, the
server warming up or degraded, or the wrong standby model loaded) or **fully** (endpoint unreachable or 0 models
loaded), both the Cloud Orch chip and the Agent Lights pill rim flash vivid red — the Zen auto-dim wakes instantly
so you can't miss it — and the `lights` TUI and the `tmux` status bar highlight `AI-DOWN` (full outage) or
`PARTIAL` (degraded) immediately.

### Any other agent

Anything that can run a command when it starts working, finishes or waits for you can drive a dot:

```bash
python3 ~/agent-lights/host/status_hook.py --agent aider --state working     # also: done, needs_you, error, ended
```

- Add `--session <id>` if the agent has session ids; without it you get one dot per running process.
- If the agent's hooks send a JSON event on stdin with `hook_event_name` (the Claude Code format, which Factory Droid,
  Qwen Code and others also use), leave out `--state`: `status_hook.py --agent droid` reads the event itself.
- Put the agent in the `agents` list above to give it a slot. For Reopen, add its resume command:
  `"resume": {"aider": "aider --restore-chat-history"}` (`{id}` and `{cwd}` are filled in).

## Security

- The status server needs a **token** for everything except `/health`. The token is 64 random hex characters in
  `~/.config/agent-lights/token`, created on first start with mode 600. It also only answers loopback, Tailscale
  and private-network addresses.
- **Close** only ends live terminal sessions that the hooks recorded, matched by process ID and start time.
  It never touches gateways or background runs. Each close is logged: `journalctl --user -u agent-lights`.
- Traffic is plain HTTP. On a network you don't trust, use [Tailscale](https://tailscale.com) (encrypted) or bind
  the server to localhost and use an ssh tunnel: `AGENT_LIGHTS_BIND=127.0.0.1 bash host/install.sh`, then
  `ssh -L 8777:localhost:8777 you@host` and `-Server localhost`.
- The pill only reads its own settings file. It changes no SSH keys, SSH config or Windows Terminal settings.

## How it works

- **Antigravity CLI / Claude Code / Codex / Cursor / Grok:** command hooks run `host/status_hook.py`, which writes one small JSON
  file per session to `~/.local/state/agent-lights/sessions/`. It records the agent's process ID and start time,
  and whether it sits in a real terminal tab. **Hermes:** the `hermes/agent-lights` plugin writes the same files.
- **Codex** runs hooks in one background server shared by all your Codex windows, so the hook finds the window
  each conversation belongs to: by its id for `codex resume <id>`, otherwise the newest window in that folder.
- **Esc:** Claude Code fires no hook when you interrupt it (older Codex neither), so the server reads the end of the
  transcript to turn a stuck yellow or red dot green.
- A hook never blocks its agent: it prints nothing and always exits 0, even if this folder is deleted.
- **`host/proc_compat.py`** makes session detection portable: it reads Linux `/proc` directly and falls back to
  `ps`/`lsof` on macOS, so the same hooks work on both.
- **`host/status_server.py`** (Python standard library only) drops a session the moment its process exits. It works
  out whether the session is in tmux (attached or not), a plain ssh tab or a desktop terminal, and serves `/status`.
- **`host/agent_lights_tui.py`** is the stdlib-only terminal UI behind `lights` / `agent-lights-tui`, rendering the
  Hero Lights Bar and session list for phones and SSH terminals, and managing the optional `tmux` status bar.
- **`host/cloud_orch_toggle.py`** is the zero-dependency Cloud Orch toggle behind `agent-lights-orch`: it probes
  your local AI endpoints, reports `health` / `model` / `spec`, and drives the Cloud Orch chip and the red outage
  alert.
- **`windows/AgentLights.ps1`** is a WinForms pill compiled at launch by Windows PowerShell. It polls every 2 s, and
  tries each address you gave in order (e.g. Tailscale first, then LAN). Open writes a small `.cmd` that runs
  `ssh -t <host> ~/.local/bin/agent-lights-open <session>` in a new tab of its own Windows Terminal window.
- Nothing hooks into games or video players. It's an ordinary top-most desktop window.

## If the pill looks wrong

- **Is it checking in?** On the agent machine:
  `curl -s -H "X-Agent-Lights-Token: $(cat ~/.config/agent-lights/token)" localhost:8777/status | python3 -m json.tool | grep -A6 '"pills"'`
  lists every pill that polled in the last 24 h: its address, version, and whether its token was ok, wrong or
  not sent at all. Not listed = the pill isn't running or can't reach this machine.
- **What does the pill say?** On Windows: `%APPDATA%\AgentLights\pill.log` has one line per start, each change between
  connected and can't reach (with the reason), and any error. `install.ps1` prints the pill's first word when it starts it.
- A red edge with grey rings = it can't reach the machine, or the token is wrong (hover the pill for which).

## Uninstall

- Linux/macOS: `bash ~/agent-lights/host/uninstall.sh`
- Windows: right-click the pill → Exit. Then delete `%LOCALAPPDATA%\AgentLights`, `%APPDATA%\AgentLights` and
  `Agent Lights` from the Startup folder (`shell:startup`).

## Not yet

- A native macOS menu-bar pill (a compiled Swift `.app`). Until then, the macOS menu bar works through SwiftBar
  with `lights --bar-plain`; the server side works as is.
- Agents running natively on Windows. The hooks read Linux `/proc` (macOS is covered via `ps`/`lsof`); a Windows
  fallback exists but native Windows agents are untested.
- Built-in hooks for Gemini CLI, GitHub Copilot CLI and opencode (all have hook or plugin systems; point them at
  the generic [Any other agent](#any-other-agent) hook command until then).

## License

MIT