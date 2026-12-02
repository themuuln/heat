#!/bin/sh
if [ -n "${HEAT_FAKE_AGENT:-}" ]; then
  echo "$HEAT_FAKE_AGENT --run"
else
  echo "/sbin/launchd"
fi
