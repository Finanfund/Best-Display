#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bin="$PWD/Best Display.app/Contents/MacOS/BestDisplay"
mode=${1:---run}
case "$mode" in
  --run|--debug|--verify|--logs|--telemetry) ;;
  *) echo "usage: $0 [--debug|--verify|--logs|--telemetry]"; exit 2 ;;
esac
for pid in $(pgrep -x BestDisplay || true); do
  if [[ "$(ps -p "$pid" -o comm=)" == "$bin" ]]; then
    kill -TERM "$pid"
  fi
done
./build.sh
if [[ "$mode" == --debug ]]; then
  HOME="$PWD/.local/home" TMPDIR="$PWD/.local/tmp/" exec lldb -- "$bin"
fi
open -g "$PWD/Best Display.app"
case "$mode" in
  --verify) sleep 2; pgrep -x BestDisplay ;;
  --logs|--telemetry) /usr/bin/log stream --style compact --predicate 'process == "BestDisplay"' ;;
esac
