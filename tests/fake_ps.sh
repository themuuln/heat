#!/bin/sh
# Records each invocation when HEAT_FAKE_PS_COUNT names a file, so tests can
# assert the guard skips the process scan on ordinary hot ticks.
if [ -n "${HEAT_FAKE_PS_COUNT:-}" ]; then
  echo ps >> "$HEAT_FAKE_PS_COUNT"
fi
if [ -n "${HEAT_FAKE_AGENT:-}" ]; then
  echo "$HEAT_FAKE_AGENT --run"
else
  echo "/sbin/launchd"
fi
