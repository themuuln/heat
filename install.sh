#!/usr/bin/env bash
# Installs heat: sensor binary, CLI, screenshot-free LaunchAgent, and the
# three exact pmset grants it needs. Prompts for the admin password once.
# Re-running is safe; use --menu to also build and install the menu bar app.
set -euo pipefail

MENU=0
for arg in "$@"; do
  case "$arg" in
    --menu) MENU=1 ;;
    -h|--help)
      echo "usage: ./install.sh [--menu]"
      exit 0 ;;
    *)
      echo "install: unknown option: $arg" >&2
      echo "usage: ./install.sh [--menu]" >&2
      exit 2 ;;
  esac
done

HERE=$(cd "$(dirname "$0")" && pwd -P)
SUPPORT="$HOME/Library/Application Support/heat"
LOGS="$HOME/Library/Logs/heat"
AGENT="$HOME/Library/LaunchAgents/com.themuuln.heat.guard.plist"
LABEL="com.themuuln.heat.guard"
USER_NAME=$(id -un)

command -v xcrun >/dev/null || { echo "install: xcrun/clang needed (Xcode CLT)"; exit 1; }
mkdir -p "$SUPPORT" "$LOGS" "$HOME/bin"

echo "building heat-sensors"
xcrun clang -O2 -Wno-missing-field-initializers -o "$SUPPORT/heat-sensors" \
  "$HERE/smc.c" -framework IOKit -framework CoreFoundation
install -m 755 "$HERE/heat" "$SUPPORT/heat"
ln -sfn "$SUPPORT/heat" "$HOME/bin/heat"

echo "installing the three pmset grants"
SUDOERS_TMP=$(mktemp)
cat > "$SUDOERS_TMP" <<GRANTS
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 0
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 1
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset sleepnow
GRANTS
GRANT_CMD="/usr/sbin/visudo -c -f '$SUDOERS_TMP' >/dev/null && /usr/bin/install -m 0440 -o root -g wheel '$SUDOERS_TMP' /etc/sudoers.d/heat"
if sudo -n true 2>/dev/null; then
  sudo sh -c "$GRANT_CMD"
else
  echo "  approve the macOS admin dialog (Touch ID or password)"
  osascript -e "do shell script \"$GRANT_CMD\" with administrator privileges" >/dev/null
fi
rm -f "$SUDOERS_TMP"

cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>$SUPPORT/heat</string><string>guard</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HEAT_HOT_C</key><string>85</string>
    <key>HEAT_COOL_C</key><string>62</string>
    <key>HEAT_SLEEP_C</key><string>92</string>
    <key>HEAT_COOL_HOLD</key><string>600</string>
    <key>HEAT_SLEEP_TICKS</key><string>2</string>
    <key>HEAT_DEFER_AGENTS</key><string>1</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>30</integer>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$LOGS/guard.log</string>
  <key>StandardErrorPath</key><string>$LOGS/guard.err.log</string>
</dict>
</plist>
PLIST
chmod 644 "$AGENT"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$AGENT"
launchctl kickstart -k "gui/$(id -u)/$LABEL"

if [ "$MENU" = 1 ]; then
  echo "building the menu bar app"
  "$HERE/menu/build.sh"
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/HeatMenu.app"
  cp -R "$HERE/menu/HeatMenu.app" "$HOME/Applications/"
  echo "open ~/Applications/HeatMenu.app"
fi

sleep 2
echo
"$HOME/bin/heat" status || true
echo
echo "installed: heat status | heat watch | tail -f $LOGS/guard.log"
