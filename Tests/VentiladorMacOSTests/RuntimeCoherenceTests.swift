import XCTest
@testable import VentiladorMacOS

final class RuntimeCoherenceTests: XCTestCase {
    func testNewFanBindingUsesMeasuredHotspotWithoutInventingPhysicalRoles() {
        XCTAssertEqual(FanRuntimePresentationPolicy.thermalBinding(savedRawValue: nil), .hotspot)
        XCTAssertEqual(FanRuntimePresentationPolicy.thermalBinding(savedRawValue: "invalid"), .hotspot)
        XCTAssertEqual(FanRuntimePresentationPolicy.thermalBinding(savedRawValue: "invalid", previous: .gpu), .gpu)
        XCTAssertEqual(
            FanRuntimePresentationPolicy.thermalBinding(savedRawValue: FanThermalSourceBinding.cpu.rawValue), .cpu)
        XCTAssertEqual(
            FanRuntimePresentationPolicy.thermalBinding(
                savedRawValue: FanThermalSourceBinding.gpu.rawValue, previous: .cpu), .gpu)
    }

    func testAutomaticPresentationCannotShowTheRetainedIntelligentProfile() {
        XCTAssertEqual(
            FanRuntimePresentationPolicy.profileName(mode: .auto, selectedProfileName: "Inteligente", hasFans: true),
            "Automático")
        XCTAssertEqual(
            FanRuntimePresentationPolicy.profileName(mode: nil, selectedProfileName: "Inteligente", hasFans: true),
            "Modo mixto")
        XCTAssertEqual(
            FanRuntimePresentationPolicy.profileName(mode: nil, selectedProfileName: "Inteligente", hasFans: false),
            "Solo monitoreo")
        XCTAssertEqual(
            FanRuntimePresentationPolicy.profileName(mode: .smart, selectedProfileName: "Trabajo", hasFans: true),
            "Trabajo")
    }

    func testStorefrontAndWineInfrastructureDoNotEstablishGamingEvidence() {
        for (id, name) in [
            ("com.valvesoftware.steam", "Steam"), ("com.epicgames.EpicGamesLauncher", "Epic Games Launcher"),
            ("com.codeweavers.CrossOver", "CrossOver"), ("com.isaacmarovitz.Whisky", "Whisky"),
            ("com.valvesoftware.steam.helper.renderer", "Steam Helper (Renderer)"), ("", "winewrapper.exe"),
        ] {
            XCTAssertTrue(ProcessTreeInspectionPolicy.isGamingLauncher(bundleID: id, localizedName: name))
            XCTAssertFalse(ProcessTreeInspectionPolicy.hasGamingWorkloadEvidence(bundleID: id, localizedName: name))
            XCTAssertFalse(
                ProcessTreeInspectionPolicy.permitsDemandingContribution(
                    bundleID: id, localizedName: name, cpuFraction: 0.12))
            XCTAssertTrue(
                ProcessTreeInspectionPolicy.permitsDemandingContribution(
                    bundleID: id, localizedName: name, cpuFraction: 0.80))
        }
    }

    func testRealGamesAndEmulatorsKeepTheirExistingEvidenceAndThermalProtections() {
        for (id, name) in [
            ("com.codeweavers.CrossOverHelper.007FirstLight", "007FirstLight"),
            ("com.example.game", "Game"), ("", "rdr2.exe"), ("org.dolphin-emu.dolphin", "Dolphin"),
        ] {
            XCTAssertFalse(ProcessTreeInspectionPolicy.isGamingLauncher(bundleID: id, localizedName: name))
            XCTAssertTrue(ProcessTreeInspectionPolicy.hasGamingWorkloadEvidence(bundleID: id, localizedName: name))
            XCTAssertTrue(
                ProcessTreeInspectionPolicy.permitsDemandingContribution(
                    bundleID: id, localizedName: name, cpuFraction: 0.12))
        }
        XCTAssertTrue(
            FanDiagnosticPolicy.shouldAbortForThermalDemand(
                targetRPM: 3000, controlTemperature: 95, minimumRPM: 1200, maximumRPM: 6000))
    }

    @MainActor
    func testPowerAutomationLeavesExplicitAutomaticControlWithMacOS() throws {
        let monitor = FanMonitorService(previewMode: true)
        monitor.profileStore.autoPowerSwitchEnabled = true
        let profile = try XCTUnwrap(monitor.profileStore.addFixedSpeedProfile(name: "Energía", rpm: 4000))
        monitor.profileStore.acProfileID = profile.id
        monitor.profileStore.batteryProfileID = profile.id
        XCTAssertTrue(monitor.activateQuickPreset(.macOSAuto))
        let selected = monitor.profileStore.selectedProfileID
        monitor.evaluateAutoPowerSwitch()
        XCTAssertEqual(monitor.profileStore.selectedProfileID, selected)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto && $0.targetRPM == nil })
    }

    @MainActor
    func testPowerAutomationStillAppliesWhileTheUserHasChosenAppControl() throws {
        let monitor = FanMonitorService(previewMode: true)
        monitor.profileStore.autoPowerSwitchEnabled = true
        let profile = try XCTUnwrap(monitor.profileStore.addFixedSpeedProfile(name: "Energía", rpm: 4000))
        monitor.profileStore.acProfileID = profile.id
        monitor.profileStore.batteryProfileID = profile.id
        XCTAssertTrue(monitor.activateSmartMode())
        monitor.evaluateAutoPowerSwitch()
        XCTAssertEqual(monitor.profileStore.selectedProfileID, profile.id)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .manual && $0.targetRPM == 4000 })
    }
}
