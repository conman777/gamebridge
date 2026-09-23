#!/bin/zsh
set -euo pipefail
project_dir="$(cd "$(dirname "$0")" && pwd)"
exec "$project_dir/dist/GameBridge.app/Contents/MacOS/GameBridge" --data-dir "$project_dir/../work/gamebridge-data"
