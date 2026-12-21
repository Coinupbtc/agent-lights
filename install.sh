#!/usr/bin/env bash
# Agent Lights — one-line bootstrap installer
# Usage: curl -fsSL https://raw.githubusercontent.com/Coinupbtc/agent-lights/main/install.sh | bash
set -euo pipefail

REPO="${AGENT_LIGHTS_REPO:-https://github.com/Coinupbtc/agent-lights}"
REF="${AGENT_LIGHTS_REF:-main}"
DIR="${AGENT_LIGHTS_DIR:-$HOME/.local/share/agent-lights}"

step() { printf '\n\033[1;36m==>\033[0m \033[1m%s\033[0m\n' "$1"; }
info() { printf '    %s\n' "$1"; }

# --- Windows Git Bash: point to native paths instead of failing silently ---
case "$(uname -s 2>/dev/null || true)" in
  MINGW*|MSYS*|CYGWIN*)
    step "Windows detected (Git Bash)"
    info "For the native Windows pill, run this in PowerShell:"
    info "  irm https://raw.githubusercontent.com/Coinupbtc/agent-lights/main/windows/install.ps1 | iex"
    info "Or use WSL:  wsl --install   then re-run this script inside WSL."
    exit 0 ;;
esac

# --- Reuse an existing checkout when run from inside one ---
SCRIPT_DIR="$(cd "$(dirname -- "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || pwd)"
if [ -f "$SCRIPT_DIR/host/install.sh" ]; then
  step "Using existing checkout at $SCRIPT_DIR"
  REPO_DIR="$SCRIPT_DIR"
else
  step "Fetching Agent Lights ($REF)"
  if command -v git >/dev/null 2>&1; then
    if [ -d "$DIR/.git" ]; then
      info "Updating existing clone in $DIR"
      git -C "$DIR" pull --ff-only || true
    else
      info "Cloning into $DIR"
      rm -rf "$DIR"
      git clone --depth 1 --branch "$REF" "$REPO.git" "$DIR"
    fi
  else
    info "git not found — falling back to tarball download"
    TARBALL="$REPO/archive/refs/heads/$REF.tar.gz"
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    if command -v curl >/dev/null 2>&1; then
      curl -fsSL "$TARBALL" -o "$TMP/src.tar.gz"
    elif command -v wget >/dev/null 2>&1; then
      wget -qO "$TMP/src.tar.gz" "$TARBALL"
    else
      echo "Error: need curl or wget to download (or install git)." >&2
      exit 1
    fi
    mkdir -p "$TMP/x"
    tar -xzf "$TMP/src.tar.gz" -C "$TMP/x"
    EXTRACTED="$(find "$TMP/x" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    rm -rf "$DIR"
    mkdir -p "$(dirname "$DIR")"
    mv "$EXTRACTED" "$DIR"
  fi
  REPO_DIR="$DIR"
fi

# --- Ensure python3 ---
if ! command -v python3 >/dev/null 2>&1; then
  step "python3 not found"
  info "Install it with one of:"
  info "  Debian/Ubuntu/WSL/Raspberry Pi:  sudo apt install python3"
  info "  macOS (Homebrew):                brew install python3"
  info "  Fedora:                          sudo dnf install python3"
  info "  Arch:                            sudo pacman -S python"
  exit 1
fi

# --- Hand off to the real installer, passing through any flags ---
step "Running host installer"
exec bash "$REPO_DIR/host/install.sh" "$@"