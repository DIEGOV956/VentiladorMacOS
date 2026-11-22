#!/bin/bash
# Compare verified code signatures with the Team ID used by the update policy.
set -euo pipefail

EXPECTED_TEAM_ID="${1:-}"
if [ "$#" -lt 2 ] || [ "${#EXPECTED_TEAM_ID}" -lt 2 ] || [ "${#EXPECTED_TEAM_ID}" -gt 16 ] || \
   [[ "$EXPECTED_TEAM_ID" == *[!A-Za-z0-9]* ]]; then
    echo "Usage: bash Scripts/verify_signing_team.sh <team-id> <signed-path> [...]" >&2
    exit 64
fi
shift

for signed_path in "$@"; do
    if ! codesign --verify --strict "$signed_path"; then
        echo "❌ Could not verify release signature: $signed_path" >&2
        exit 1
    fi
    if ! signing_details="$(codesign --display --verbose=4 "$signed_path" 2>&1)"; then
        echo "❌ Could not inspect release signing team: $signed_path" >&2
        exit 1
    fi
    actual_team_id="$(printf '%s\n' "$signing_details" | awk '
        /^TeamIdentifier=/ { sub(/^TeamIdentifier=/, ""); print; exit }
    ')"
    if [ "$actual_team_id" != "$EXPECTED_TEAM_ID" ]; then
        echo "❌ Release signing team mismatch: expected $EXPECTED_TEAM_ID; found ${actual_team_id:-missing} ($signed_path)" >&2
        exit 1
    fi
done
