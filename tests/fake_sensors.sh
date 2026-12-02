#!/bin/sh
[ "${HEAT_FAKE_JSON:-}" = "none" ] && exit 1
if [ -n "${HEAT_FAKE_JSON:-}" ]; then
  printf '%s\n' "$HEAT_FAKE_JSON"
else
  echo '{"cpu":70,"max":80,"cluster":60,"hotspot":80,"core_n":33,"cluster_n":16,"valid_n":100}'
fi
