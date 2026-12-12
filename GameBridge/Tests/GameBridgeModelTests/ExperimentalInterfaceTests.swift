import AppKit
import SwiftUI
import XCTest
@testable import GameBridge
@testable import GameBridgeCore

/// Exercise actual SwiftUI controls with isolated, synthetic data. Optional CI
/// images draw our own views only, without capturing the desktop or other apps.
final class ExperimentalInterfaceTests: XCTestCase {
    @MainActor func testEngineSelectionIsIsolatedAndSafeModePreventsWork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = BridgeModel(arguments: ["GameBridge", "--safe-mode", "--data-dir", root.path], experimental: true)
        XCTAssertTrue(model.usesManagedEngine)
        XCTAssertTrue(model.safeMode)
        let original = model.paths.runtime
        var draft = model.settings
        draft.providerID = ExperimentalEngine.legacyID
        try model.saveSettings(draft)
        XCTAssertTrue(model.paths.runtime.path.hasSuffix("/runtimes/" + ExperimentalEngine.legacyID))
        XCTAssertNotEqual(original, model.paths.runtime)
        model.runEngineCheck()
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.engineCheck)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.paths.runtime.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.paths.root.appendingPathComponent("prefixes").path))
    }

    @MainActor func testExperimentalLayoutAtMinimumWindowSize() async throws {
        guard let path = ProcessInfo.processInfo.environment["GAMEBRIDGE_UI_OUTPUT"] else {
            throw XCTSkip("Set GAMEBRIDGE_UI_OUTPUT in an interactive Mac test session to render isolated views.")
        }
        let fm = FileManager.default
        let output = URL(fileURLWithPath: path)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        _ = NSApplication.shared
        let model = BridgeModel(arguments: ["GameBridge", "--safe-mode", "--data-dir", root.path], experimental: true)
        model.selection = "Preferences"
        try await render(BridgeView().environmentObject(model), at: output.appendingPathComponent("missing.png"))
        var draft = model.settings
        draft.providerID = ExperimentalEngine.id
        try model.saveSettings(draft)
        try await render(BridgeView().environmentObject(model), at: output.appendingPathComponent("original.png"))
        draft.providerID = ExperimentalEngine.legacyID
        try model.saveSettings(draft)
        let sample = EngineCheckReport(schemaVersion: 1, provider: draft.providerID, version: "fixture", macOS: "15",
            metalDeviceAvailable: true, gameplayVerified: false, checks: EngineCheckProbe.allCases.map { probe in
                switch probe {
                case .vectors: return probe.evaluate("VECTORS bits=64 avx=1 avx2=1 win_avx2=0\nPASS vectors")
                case .readback11, .readback11x86: return probe.result(.passed, "All 153 pixels matched. Feature level 11_1.")
                case .readback12: return probe.result(.failed, "The rendered pixels did not match.")
                case .present12: return probe.result(.skipped, "The corresponding pixel check did not pass.")
                case .present11, .present11x86: return probe.result(.passed, "Presented four frames with changing geometry and colors.")
                case .ddraw, .ddrawx86, .present8x86, .present9, .present9x86:
                    return probe.result(.passed, "All 24,576 pixels matched across four presented frames.")
                default: return probe.result(.passed, "Synthetic test result.")
                }
            })
        let results = EngineCheckPanel(unsaved: false, report: sample).frame(maxWidth: 710).padding()
            .environmentObject(model)
        try await render(results, at: output.appendingPathComponent("checks.png"), height: 900)
    }

    @MainActor private func render<Content: View>(_ content: Content, at output: URL, height: CGFloat = 600) async throws {
        let bounds = NSRect(x: 0, y: 0, width: 860, height: height)
        let view = NSHostingView(rootView: content.frame(width: 860, height: height).background(Color.bridgeBase)
            .environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(nanoseconds: 300_000_000)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 4000)
        try png.write(to: output, options: .withoutOverwriting)
    }
}
