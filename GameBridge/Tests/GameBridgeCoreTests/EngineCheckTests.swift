import Foundation
import XCTest
@testable import GameBridgeCore

final class EngineCheckTests: XCTestCase {
    func testEachEngineGetsOnlyTheGuestProgramsItSupports() {
        let arm = EngineCheckProbe.selected(for: ExperimentalEngine.metalID)
        XCTAssertTrue(arm.contains(.readback12))
        XCTAssertEqual(arm.last, .present12)
        XCTAssertFalse(arm.contains(where: \.is32))
        let compat = EngineCheckProbe.selected(for: ExperimentalEngine.compatID)
        XCTAssertEqual(compat, [.platform, .vectors, .ddraw, .dx10, .readback11, .present11])
        XCTAssertFalse(EngineCheckProbe.vectors.requiresGPU)
        XCTAssertFalse(EngineCheckProbe.ddraw.requiresGPU)
        XCTAssertTrue(EngineCheckProbe.present9.isLegacy3DWindow)
        let rosetta = EngineCheckProbe.selected(for: ExperimentalEngine.legacyID)
        XCTAssertTrue(rosetta.contains(.wow64))
        XCTAssertTrue(rosetta.contains(.readback11x86))
        XCTAssertEqual(rosetta.last, .present12)
        XCTAssertTrue(EngineCheckProbe.selected(for: "unknown-engine").isEmpty)
        XCTAssertTrue(EngineCheckProbe.selected(for: ExperimentalEngine.id).isEmpty)
    }

    func testVectorInstructionsAreMeasuredSeparatelyFromWindowsFeatureFlags() {
        func measure(_ flags: String) -> EngineCheckReport.Entry {
            EngineCheckProbe.vectors.evaluate("VECTORS bits=64 " + flags + "\r\nPASS vectors\r\n")
        }
        XCTAssertEqual(measure("avx=1 avx2=1 win_avx2=1").state, .passed)
        let limited = measure("avx=1 avx2=1 win_avx2=1 xsave=0")
        XCTAssertEqual(limited.state, .passed)
        XCTAssertTrue(limited.detail.contains("XSAVE"))
        XCTAssertTrue(limited.detail.contains("FEX"))
        XCTAssertEqual(measure("avx=1 avx2=0 win_avx2=1 xsave=0").state, .failed)
        XCTAssertEqual(measure("avx=1 avx2=1 win_avx2=0 xsave=0").state, .failed)
        let hidden = measure("avx=1 avx2=1 win_avx2=0")
        XCTAssertEqual(hidden.state, .passed)
        XCTAssertTrue(hidden.detail.contains("does not advertise"))
        XCTAssertEqual(measure("avx=1 avx2=0 win_avx2=0").state, .skipped)
        XCTAssertEqual(measure("avx=0 avx2=0 win_avx2=0").state, .skipped)
        XCTAssertEqual(measure("avx=0 avx2=1 win_avx2=1").state, .failed)
        XCTAssertEqual(measure("avx=0 avx2=0 win_avx2=1").state, .failed)
        XCTAssertEqual(EngineCheckProbe.vectors.evaluate("PASS vectors").state, .failed)
        let record = "VECTORS bits=64 avx=1 avx2=1 win_avx2=1\n"
        XCTAssertEqual(EngineCheckProbe.vectors.evaluate(record).state, .failed)
        XCTAssertEqual(EngineCheckProbe.vectors.evaluate(record + record + "PASS vectors").state, .failed)
    }

    func testOnlyTheRosettaVectorFixtureOnMacOS15CanTestWithoutXSAVE() {
        let engine = ExperimentalEngine.legacyID
        func args(_ id: String, _ os: String, _ rosetta: Bool = true,
                  _ arch: String = "arm64", _ probe: EngineCheckProbe = .vectors) -> [String] {
            let host = EngineHost(architecture: arch, osVersion: os, rosettaInstalled: rosetta)
            return probe.diagnosticArguments(provider: id, host: host)
        }
        XCTAssertEqual(args(engine, "15.8.3"), ["--rosetta-15"])
        for version in ["14.6", "26.7.2", "27.0", "unknown"] {
            XCTAssertEqual(args(engine, version), [])
        }
        XCTAssertEqual(args(engine, "15.8.3", false), [])
        XCTAssertEqual(args(engine, "15.8.3", true, "x86_64"), [])
        for other in ExperimentalEngine.choices where other != engine {
            XCTAssertEqual(args(other, "15.8.3"), [])
        }
        for probe in EngineCheckProbe.allCases where probe != .vectors {
            XCTAssertEqual(args(engine, "15.8.3", true, "arm64", probe), [])
        }
    }

    func testWrongBitnessOrMereLibraryLoadingCannotPassThePixelCheck() {
        let correct = "PASS readback dx11 bits=32 pixels=153 feature=0xb100\r\n"
        let pixels = EngineCheckProbe.readback11x86
        XCTAssertEqual(pixels.evaluate(correct).state, .passed)
        XCTAssertTrue(pixels.evaluate(correct).detail.contains("11_1"))
        for invalid in [correct.replacingOccurrences(of: "0xb100", with: "other"), "", "PASS metal modules 32", correct.replacingOccurrences(of: "153", with: "152"),
                        correct.replacingOccurrences(of: "bits=32", with: "bits=64")] {
            XCTAssertEqual(pixels.evaluate(invalid).state, .failed)
        }
        XCTAssertEqual(EngineCheckProbe.readback12.evaluate(correct).state, .failed)
        let present = "PASS present dx11 bits=64 frames=4"
        XCTAssertEqual(EngineCheckProbe.present11.evaluate(present).state, .passed)
        XCTAssertEqual(EngineCheckProbe.present11.evaluate(present + "0").state, .failed)
        XCTAssertEqual(EngineCheckProbe.present11x86.evaluate(present).state, .failed)
        XCTAssertEqual(EngineCheckProbe.present11x86.evaluate(correct).state, .failed)
        let window12 = "PASS present dx12 bits=64 frames=4 pixels=61440"
        XCTAssertEqual(EngineCheckProbe.present12.evaluate(window12).state, .passed)
        for invalid in [present, window12 + "0", window12.replacingOccurrences(of: "61440", with: "61439")] {
            XCTAssertEqual(EngineCheckProbe.present12.evaluate(invalid).state, .failed)
        }
        let failure = EngineCheckProbe.present12.failure("D3D12_WINDOW_FAILED line=81 hr=0x887a0005", exitCode: 1)
        XCTAssertEqual(failure.detail, "DirectX returned 0x887A0005.")
        XCTAssertEqual(EngineCheckProbe.modules.evaluate("PASS metal modules 32").state, .failed)
        let platform = "PLATFORM bits=64 page=4096 atomic_ms=0.32 audio_query=0 controller_query=1167\nPASS platform\n"
        XCTAssertEqual(EngineCheckProbe.platform.evaluate(platform).state, .passed)
        XCTAssertEqual(EngineCheckProbe.wow64.evaluate(platform).state, .failed)
        XCTAssertEqual(EngineCheckProbe.platform.evaluate("PASS platform").state, .failed)
    }

    func testMissingMeshSelectorOffersAnAppropriateAlternativeWithoutLogText() {
        let log = "private-data setMeshBytes:length:atIndex: unrecognized selector sent to instance"
        let check = EngineCheckProbe.present11x86.failure(log, exitCode: 1)
        XCTAssertEqual(check.state, .failed)
        XCTAssertTrue(check.detail.contains("32-bit windowed rendering"))
        XCTAssertFalse(check.detail.contains("private-data"))
        XCTAssertTrue(EngineCheckProbe.present11.failure(log, exitCode: 1).detail.contains("FEX + DXMT"))
    }

    func testLegacyChecksRequireTheRightAPIArchitectureAndPixelCount() {
        let twoD = "PASS present ddraw bits=32 frames=4 pixels=24576\r\n"
        XCTAssertEqual(EngineCheckProbe.ddrawx86.evaluate(twoD).state, .passed)
        XCTAssertEqual(EngineCheckProbe.ddraw.evaluate(twoD).state, .failed)
        XCTAssertEqual(EngineCheckProbe.present9x86.evaluate(twoD).state, .failed)
        let good = "PASS dx9 readback bits=32 pixels=4096\r\n"
        XCTAssertEqual(EngineCheckProbe.dx9.evaluate(good).state, .passed)
        XCTAssertEqual(EngineCheckProbe.dx9x64.evaluate(good).state, .failed)
        XCTAssertEqual(EngineCheckProbe.dx8.evaluate(good).state, .failed)
        XCTAssertEqual(EngineCheckProbe.dx8.evaluate("PASS dx8 adapter").state, .failed)
        XCTAssertEqual(EngineCheckProbe.dx9.evaluate("PASS dx9 readback bits=32 pixels=0").state, .failed)
        let frames = "PASS present dx9 bits=32 frames=4 pixels=24576\r\n"
        XCTAssertEqual(EngineCheckProbe.present9x86.evaluate(frames).state, .passed)
        for invalid in [good, frames.replacingOccurrences(of: "24576", with: "24575"),
                        frames.replacingOccurrences(of: "frames=4", with: "frames=1")] {
            XCTAssertEqual(EngineCheckProbe.present9x86.evaluate(invalid).state, .failed)
        }
        XCTAssertEqual(EngineCheckProbe.present8x86.evaluate(frames).state, .failed)
        XCTAssertEqual(EngineCheckProbe.present9.evaluate(frames).state, .failed)
        XCTAssertEqual(EngineCheckProbe.vulkan.evaluate("PASS vulkan bits=64 devices=0").state, .failed)
        XCTAssertEqual(EngineCheckProbe.vulkanx86.evaluate("PASS vulkan bits=64 devices=1").state, .failed)
        XCTAssertEqual(EngineCheckProbe.vulkanx86.evaluate("PASS vulkan bits=32 devices=1").state, .passed)
    }

    func testReportOnlyExtractsRecognizedGraphicsFailuresAndCodes() {
        let probe = EngineCheckProbe.readback12
        let output = "/private/name/game.exe\nCHECK_FAILED line=67 hr=0x80004005\n"
        XCTAssertEqual(probe.failure(output, exitCode: 1).detail, "DirectX returned 0x80004005.")
        XCTAssertEqual(probe.failure(output + "Failed to create MTLResidencySet: private", exitCode: 1).detail,
                       "Metal could not allocate a residency set. Try DirectX 11 if the game supports it.")
        XCTAssertEqual(probe.failure("CHECK_FAILED line=67 hr=0xNotAPath\n", exitCode: 1).detail,
                       "The Windows check exited with code 1.")
        XCTAssertFalse(probe.failure("private sign-in data", exitCode: nil).detail.contains("private"))
        XCTAssertEqual(probe.failure("PIXEL_MISMATCH", exitCode: 2).state, .failed)
    }

    func testCheckAdviceRespectsArchitectureAndNamesOnlyAnAvailableAlternative() {
        let report = EngineCheckReport(schemaVersion: 1, provider: ExperimentalEngine.legacyID,
            version: "test", macOS: "15.8", metalDeviceAvailable: true, gameplayVerified: false,
            checks: [EngineCheckProbe.readback11.result(.passed, "OK"), EngineCheckProbe.present11.result(.passed, "OK"),
                     EngineCheckProbe.readback11x86.result(.failed, "Pixel mismatch."),
                     EngineCheckProbe.readback12.result(.skipped, "No residency sets.")])
        XCTAssertNil(report.warning(renderer: .dx11, architecture: .x64))
        XCTAssertNil(report.warning(renderer: .dx11, architecture: nil))
        XCTAssertNil(report.warning(renderer: .dx11, architecture: .arm64ec))
        XCTAssertTrue(report.warning(renderer: .dx11, architecture: .x86)?.contains("Pixel mismatch") == true)
        XCTAssertTrue(report.warning(renderer: .dx12, architecture: .x64)?.contains("DirectX 11 passed") == true)
        XCTAssertNil(report.warning(renderer: .dx12, architecture: .x86))
        XCTAssertNil(report.warning(renderer: .vulkan, architecture: .x64))
    }

    func testAlternativeNeedsMatchingCPUAndSuccessfulPresentationOnTheSameSystem() {
        func report(_ provider: String, _ probes: [EngineCheckProbe], os: String = "15.8") -> EngineCheckReport {
            EngineCheckReport(schemaVersion: 1, provider: provider, version: "fixture", macOS: os,
                              metalDeviceAvailable: true, gameplayVerified: false,
                              checks: probes.map { $0.result(.passed, "OK") })
        }
        let source = report(ExperimentalEngine.metalID, [.platform, .readback11])
        let dxmt = ExperimentalEngine.compatID
        let passing: [EngineCheckProbe] = [.platform, .readback11, .present11]
        let alternative = report(dxmt, passing)
        XCTAssertEqual(source.testedAlternative(renderer: .dx11, architecture: .x64, among: [alternative]), dxmt)
        XCTAssertNil(source.testedAlternative(renderer: .dx11, architecture: .x86, among: [alternative]))
        XCTAssertNil(source.testedAlternative(renderer: .dx11, architecture: nil, among: [alternative]))
        XCTAssertNil(source.testedAlternative(renderer: .dx11, architecture: .x64, among: [
            report(dxmt, [.platform, .readback11]), report(dxmt, [.readback11, .present11]),
            report(dxmt, passing, os: "26.7.3"), report(source.provider, passing), report("custom", passing)
        ]))
        XCTAssertNil(source.testedAlternative(renderer: .vulkan, architecture: .x64, among: [alternative]))
        let legacy = ExperimentalEngine.legacyID
        let textures = report(legacy, [.platform, .wow64, .dx8, .dx9, .dx9x64])
        XCTAssertNil(source.testedAlternative(renderer: .dx8, architecture: .x86, among: [textures]))
        XCTAssertNil(source.testedAlternative(renderer: .dx9, architecture: .x86, among: [textures]))
        let x64 = report(legacy, [.platform, .dx9x64, .present9])
        XCTAssertEqual(source.testedAlternative(renderer: .dx9, architecture: .x64, among: [x64]), legacy)
        XCTAssertNil(source.testedAlternative(renderer: .dx9, architecture: .x86, among: [x64]))
    }

    func testSharingCannotIncludeRawLogsOrAFalseGameplayClaim() throws {
        let output = "private-path/account/game.exe\nPASS readback dx12 bits=64 pixels=153 feature=0xc200\n"
        let report = EngineCheckReport(schemaVersion: 1, provider: ExperimentalEngine.metalID,
            version: "1", macOS: "26.7", metalDeviceAvailable: true, gameplayVerified: false,
            checks: [EngineCheckProbe.readback12.evaluate(output),
                     EngineCheckProbe.platform.evaluate("private error text"),
                     EngineCheckProbe.dx10.result(.skipped, "No device")])
        XCTAssertEqual(report.summary, "1 passed · 1 failed · 1 skipped")
        let text = try report.text()
        XCTAssertFalse(text.contains("private"))
        XCTAssertFalse(text.contains("account"))
        XCTAssertTrue(text.contains("12_2"))
        XCTAssertFalse(try JSONDecoder().decode(EngineCheckReport.self, from: Data(text.utf8)).gameplayVerified)
    }

    func testSafeModeRejectsEvenBeforeInspectingAProviderOrBuildingAPrefix() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = BridgeService(paths: BridgePaths(root: root),
                                    policy: .init(safeMode: true, allowExperimentalProviders: true))
        do {
            _ = try await service.checkEngine()
            XCTFail("Safe mode allowed engine execution")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Safe mode"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}
