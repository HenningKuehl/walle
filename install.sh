#!/bin/bash
# walle installer: builds from source (needs Xcode command line tools), then puts
#   walle          -> ~/.local/bin/walle (or $WALLE_BIN)
#   walle.app      -> ~/Applications/walle.app (menu bar), opened at login
#   the skill      -> ~/.claude/skills/walle and ~/.codex/skills/walle, if those agents are here
#
#   ./install.sh                 build, install, then run `walle setup`
#   ./install.sh --no-setup      install only (agents: then `walle setup --yes ...`)
#   ./install.sh --no-app        no menu bar app
#   ./install.sh --uninstall
set -euo pipefail

BIN_DIR=${WALLE_BIN:-$HOME/.local/bin}
APP_DIR=$HOME/Applications
LOGIN_PLIST=$HOME/Library/LaunchAgents/ai.walle.bar.plist
REPO=${WALLE_REPO:-https://github.com/sidharthrajaram/walle.git}

say() { printf '  \033[38;5;172m▣\033[0m %s\n' "$*"; }

if [[ "${1:-}" == "--uninstall" ]]; then
  launchctl bootout "gui/$(id -u)/ai.walle.bar" 2>/dev/null || true
  launchctl bootout "gui/$(id -u)/ai.walle.watch" 2>/dev/null || true
  pkill -x WalleBar 2>/dev/null || true
  rm -rf "$APP_DIR/walle.app" "$LOGIN_PLIST" "$HOME/Library/LaunchAgents/ai.walle.watch.plist" \
         "$BIN_DIR/walle" "$HOME/.claude/skills/walle" "$HOME/.codex/skills/walle"
  say "walle removed. your ledger, directive and holding bay are still in ~/.walle"
  exit 0
fi

command -v swift >/dev/null || { echo "walle needs Swift: xcode-select --install"; exit 1; }

SRC=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)
if [[ ! -f "$SRC/Package.swift" ]]; then
  SRC=$(mktemp -d)/walle
  say "fetching walle"
  git clone --depth 1 -q "$REPO" "$SRC"
fi
cd "$SRC"

cat <<'ART'

    ╭─────╮
    │ ◕ ◕ │   walle
   ┌┴─────┴┐  cleans up after your coding agents
   │▣ ▣ ▣ ▣│
   ◉═══════◉

ART

say "building (release)…"
swift build -c release --product walle >/dev/null
mkdir -p "$BIN_DIR"
rm -f "$BIN_DIR/walle"; cp "$(swift build -c release --show-bin-path)/walle" "$BIN_DIR/walle"
say "walle → $BIN_DIR/walle"
case ":$PATH:" in *":$BIN_DIR:"*) ;; *) say "add to PATH: export PATH=\"$BIN_DIR:\$PATH\"";; esac

for agent in claude codex; do
  if [[ -d "$HOME/.$agent" ]]; then
    mkdir -p "$HOME/.$agent/skills/walle"
    cp skills/walle/SKILL.md "$HOME/.$agent/skills/walle/SKILL.md"
    say "skill → ~/.$agent/skills/walle"
  fi
done

ARGS=" $* "
if [[ "$ARGS" != *" --no-app "* ]]; then
  say "building the menu bar app…"
  APP=$(scripts/bundle-app.sh)
  mkdir -p "$APP_DIR"
  pkill -x WalleBar 2>/dev/null || true
  rm -rf "$APP_DIR/walle.app"
  cp -R "$APP" "$APP_DIR/walle.app"
  if [[ -f "$HOME/Library/LaunchAgents/ai.walle.bar.plist" ]]; then
    launchctl kickstart -k "gui/$(id -u)/ai.walle.bar" 2>/dev/null || true
    say "menu bar app updated and restarted"
  else
    say "menu bar app → $APP_DIR/walle.app (setup asks before turning it on)"
  fi
fi

if [[ "$ARGS" != *" --no-setup "* ]] && [[ -r /dev/tty ]] && [[ -t 1 ]]; then
  "$BIN_DIR/walle" setup < /dev/tty
  exit 0
fi

echo
say "next:  walle setup     (agents: walle setup --yes --analyst claude|codex|off)"
echo
