#!/bin/sh
state="${HEAT_FAKE_STATE:?}"
case "$1" in
  -g) printf " lowpowermode          %s\n" "$(cat "$state")" ;;
  -a) echo "$3" > "$state" ;;
  sleepnow) echo slept >> "$state.slept" ;;
esac
