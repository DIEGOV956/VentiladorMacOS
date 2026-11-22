#!/bin/bash
# Reject known personal state anywhere in the app, including extension resources.
set -euo pipefail
CONTENTS="${1:-}"
if [ -z "$CONTENTS" ] || [ ! -d "$CONTENTS" ]; then
    echo "Usage: $0 <app-contents-directory>" >&2
    exit 64
fi
for personal_resource in neural_weights.json learning_profiles.json thermal_history.csv \
    VentiladorMacOS_Profiles.json fan_profiles.json forecast_evaluation.store thermal-widget-state.json; do
    # SQLite journals and copied files may use either a dot or hyphen suffix.
    forbidden="$(find "$CONTENTS" \
        \( -name "$personal_resource" -o -name "$personal_resource.*" -o -name "$personal_resource-*" \) \
        -print -quit)"
    if [ -n "$forbidden" ]; then
        echo "❌ Release contains local learned data: $(basename "$forbidden")" >&2
        exit 1
    fi
done
