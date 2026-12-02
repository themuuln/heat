#!/usr/bin/env bash
set -euo pipefail
LABEL="com.themuuln.heat.guard"
SUPPORT="$HOME/Library/Application Support/heat"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$AGENT"
rm -f "$HOME/bin/heat"
rm -rf "$SUPPORT"
echo "removing the pmset grants (admin password required)"
sudo rm -f /etc/sudoers.d/heat
echo "uninstalled; logs kept in $HOME/Library/Logs/heat"
