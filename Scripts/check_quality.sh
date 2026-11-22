#!/bin/bash
# Local engineering gate. All hardware-control and publication tests are isolated.
set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
MODE="${1:-standard}"
case "$MODE" in
    standard|full) ;;
    *) echo "Usage: bash Scripts/check_quality.sh [standard|full]"; exit 64 ;;
esac

cd "$REPOSITORY_ROOT"
bash -n build_dmg.sh
bash -n test_stability.sh
while IFS= read -r -d '' script; do
    bash -n "$script"
done < <(find Scripts -type f -name '*.sh' -print0)
git diff --check
bash Scripts/check_lint.sh
bash Scripts/check_format.sh
bash Scripts/tests/test_release_publication.sh
bash Scripts/tests/test_native_packaging.sh
bash Scripts/tests/test_profile_capture.sh
PYTHONDONTWRITEBYTECODE=1 python3 Scripts/tests/test_thermal_history_analysis.py
PYTHONDONTWRITEBYTECODE=1 python3 Scripts/tests/test_coreai_shadow_asset.py

if [ "$MODE" = "full" ]; then
    # Run benchmarks before TSan so a second compiler does not distort timing.
    bash test_stability.sh performance
    bash test_stability.sh tsan
else
    bash test_stability.sh standard
fi

echo "Quality checks passed ($MODE)"
