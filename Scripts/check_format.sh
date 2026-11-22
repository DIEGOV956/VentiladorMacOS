#!/bin/bash
# Incremental Swift formatting gate. No source is changed without --fix.
set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
FIX=false
ALL=false
FILES=()

usage() {
    cat <<'USAGE'
Usage: bash Scripts/check_format.sh [--fix] [--all | file.swift ...]

With no paths, check the Swift files listed in this script's incremental scope.
--all checks every Swift file in Sources, Tests and Scripts, plus Package.swift.
--fix applies the same configuration before checking the selected files.
Paths are relative to the repository root; absolute paths are also accepted.
USAGE
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --fix) FIX=true ;;
        --all) ALL=true ;;
        --help|-h) usage; exit 0 ;;
        --) shift; FILES+=("$@"); break ;;
        -*) usage >&2; exit 64 ;;
        *) FILES+=("$1") ;;
    esac
    shift
done

cd "$REPOSITORY_ROOT"

if [ "$ALL" = true ]; then
    if [ "${#FILES[@]}" -ne 0 ]; then
        echo "Choose --all or explicit Swift paths, not both." >&2
        exit 64
    fi
    FILES=(Package.swift)
    while IFS= read -r -d '' file; do
        FILES+=("$file")
    done < <(find Sources Tests Scripts -type f -name '*.swift' -print0)
elif [ "${#FILES[@]}" -eq 0 ]; then
    # Keep this scope explicit while migrating existing code incrementally.
    # Add each new standalone policy/presentation helper here in its own change.
    FILES=(
        Sources/VentiladorMacOS/App/DashboardCommands.swift
        Sources/VentiladorMacOS/App/WelcomeTourPolicy.swift
        Sources/VentiladorMacOS/Views/WelcomeHelloView.swift
        Sources/VentiladorAutomationCore/NativeFanModeIntent.swift
        Sources/VentiladorMacOS/Services/SettingsPreferenceMigration.swift
        Sources/VentiladorMacOS/Services/FanRuntimePresentationPolicy.swift
        Tests/VentiladorMacOSTests/WelcomeTourTests.swift
        Tests/VentiladorMacOSTests/BackgroundControlFailureTests.swift
        Sources/VentiladorMacOS/Services/DerivedThermalMetrics.swift
        Tests/VentiladorMacOSTests/DerivedThermalMetricsTests.swift
        Tests/VentiladorMacOSTests/TolerantModelComparison.swift
        Tests/VentiladorMacOSTests/RuntimeAggregationBenchmarks.swift
        Tests/VentiladorMacOSTests/NeuralInferenceEfficiencyTests.swift
        Tests/VentiladorMacOSTests/LearningPowerBoundaryTests.swift
        Tests/VentiladorMacOSTests/ThermalEvaluationStoreEfficiencyTests.swift
        Tests/VentiladorMacOSTests/NativeFanIntentTests.swift
        Tests/VentiladorMacOSTests/SettingsPreferenceMigrationTests.swift
        Tests/VentiladorMacOSTests/RuntimeCoherenceTests.swift
        Sources/VentiladorAutomationCore/AutomationCommand.swift
        Sources/VentiladorAutomationCore/SharedThermalSnapshot.swift
        Sources/VentiladorMacOS/App/AutomationEntities.swift
        Sources/VentiladorMacOS/App/ExternalAppRoute.swift
        Sources/VentiladorMacOS/App/SystemIntegrationPublisher.swift
        Sources/VentiladorMacOS/Services/MacMaintenanceCoordinator.swift
        Sources/VentiladorMacOS/Services/LearningSummaryService.swift
        Sources/VentiladorMacOS/Services/CoreAIShadowBenchmarkService.swift
        Sources/VentiladorMacOS/Services/ThermalEvaluationService.swift
        Sources/VentiladorMacOS/Services/ThermalEvaluationStore.swift
        Sources/VentiladorMacOS/Services/ThermalForecastEvaluation.swift
        Sources/VentiladorMacOS/Views/AutomationReviewView.swift
        Sources/VentiladorMacOS/Views/NativeLearningToolsView.swift
        Sources/VentiladorWidgets/VentiladorWidgets.swift
        Tests/VentiladorMacOSTests/ExternalAppRouteTests.swift
        Tests/VentiladorMacOSTests/MacMaintenanceTests.swift
        Tests/VentiladorMacOSTests/OptionalIntelligenceTests.swift
        Tests/VentiladorMacOSTests/ThermalForecastEvaluationTests.swift
        Tests/VentiladorMacOSTests/SystemIntegrationTests.swift
        Sources/VentiladorMacOS/App/LearningTerminationObserver.swift
        Sources/VentiladorMacOS/Services/FanDiagnosticPolicy.swift
        Sources/VentiladorMacOS/Services/HistoricalThermalLearning.swift
        Sources/VentiladorMacOS/Services/ManualFanTargetPolicy.swift
        Sources/VentiladorMacOS/Services/ProfileEditingPolicy.swift
        Sources/VentiladorMacOS/Services/ProfileMenuPresentationPolicy.swift
        Sources/VentiladorMacOS/Views/ChartAxisLayout.swift
        Sources/VentiladorMacOS/Views/HistoryChartInspection.swift
        Sources/VentiladorMacOS/Views/SensorBrowserQuery.swift
        Sources/VentiladorMacOS/Views/SensorBrowserSnapshot.swift
        Sources/VentiladorSMCCore/FanControlAcquisition.swift
        Tests/VentiladorMacOSTests/FanAcquisitionBudgetTests.swift
        Tests/VentiladorMacOSTests/GlobalLearningObservationTests.swift
        Tests/VentiladorMacOSTests/LearningTerminationTests.swift
    )
fi

for file in "${FILES[@]}"; do
    if [[ "$file" != *.swift ]] || [ ! -f "$file" ]; then
        echo "Expected an existing Swift file: $file" >&2
        exit 64
    fi
done

if ! FORMATTER="$(xcrun --find swift-format 2>/dev/null)"; then
    echo "swift-format is unavailable. Select the Xcode 27 toolchain with DEVELOPER_DIR or xcode-select." >&2
    exit 69
fi

FORMATTER_VERSION="$("$FORMATTER" --version)"
echo "Checking ${#FILES[@]} Swift files with swift-format $FORMATTER_VERSION"
if [ "$FIX" = true ]; then
    "$FORMATTER" format --in-place --configuration "$REPOSITORY_ROOT/.swift-format" -- "${FILES[@]}"
fi
"$FORMATTER" lint --strict --no-color-diagnostics --configuration "$REPOSITORY_ROOT/.swift-format" -- "${FILES[@]}"
