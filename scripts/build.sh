#!/bin/zsh
# Reproducible local build for the Valora music candidate.
# No network access, no install, no publishing, no preference/player writes.
set -eu
project_root="$(cd "$(dirname "$0")/.." && pwd)"

# Candidate builds always use the native renderer. Keep direct SwiftPM builds
# available for comparing the two implementations.
export VALORA_LYRICS_EXPERIMENT="${VALORA_LYRICS_EXPERIMENT-1}"
if [[ "$VALORA_LYRICS_EXPERIMENT" != 1 ]]; then
  print -u2 'Valora packaging requires VALORA_LYRICS_EXPERIMENT=1.'
  exit 2
fi

python3 "$project_root/scripts/build_media_adapter.py"
swift build --package-path "$project_root" --scratch-path "$project_root/.build" -c release \
  --product Valora
binary_directory="$(swift build --package-path "$project_root" --scratch-path "$project_root/.build" -c release --show-bin-path)"
python3 "$project_root/scripts/package.py" --binary "$binary_directory/Valora" "$@"
