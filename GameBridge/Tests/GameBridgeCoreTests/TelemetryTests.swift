import XCTest
@testable import GameBridgeCore

final class TelemetryTests: XCTestCase {
    private let header = "ts_ms,frame_id,frame_ms,commit_ms,sync_ms,sync_count,present_latency_ms,encode_prepare_ms,encode_flush_ms,drawable_block_ms,render_passes,cmd_buffers,width,height,vram_mb"

    private func row(
        ts: Double,
        id: Int,
        frameMs: Double,
        commitMs: Double = 0.0,
        syncMs: Double = 0.0,
        syncCount: Int = 0,
        presentLatencyMs: Double = 0.0,
        encodePrepareMs: Double = 0.6,
        encodeFlushMs: Double = 1.5,
        drawableBlockMs: Double = 1.0,
        renderPasses: Int = 96,
        cmdBuffers: Int = 1,
        width: Int = 2560,
        height: Int = 1440,
        vramMB: Double = 2400.0
    ) -> String {
        String(
            format: "%.2f,%d,%.3f,%.3f,%.3f,%d,%.3f,%.3f,%.3f,%.3f,%d,%d,%d,%d,%.1f",
            ts, id, frameMs, commitMs, syncMs, syncCount, presentLatencyMs,
            encodePrepareMs, encodeFlushMs, drawableBlockMs, renderPasses, cmdBuffers,
            width, height, vramMB
        )
    }

    func testNormal60FPSTelemetryIsClassifiedAsSmooth() throws {
        // Include DXMT's initial frame 0 with 0.000 frame_ms and CRLF line endings.
        var lines = [header, row(ts: 0.03, id: 0, frameMs: 0.0, encodePrepareMs: 0, encodeFlushMs: 0, drawableBlockMs: 0, renderPasses: 0, cmdBuffers: 0, width: 2560, height: 1440, vramMB: 950.0)]
        var ts = 16.667
        for i in 1...100 {
            lines.append(row(
                ts: ts,
                id: i,
                frameMs: 16.667,
                syncMs: 0.05,
                encodePrepareMs: 0.5,
                encodeFlushMs: 1.8,
                drawableBlockMs: 2.0,
                renderPasses: 100,
                cmdBuffers: 1,
                width: 2560,
                height: 1440,
                vramMB: 2100.0 + Double(i)
            ))
            ts += 16.667
        }
        let csv = lines.joined(separator: "\r\n")
        let report = try FrameTelemetryReport.parse(csv: csv)

        XCTAssertEqual(report.frameCount, 100)
        XCTAssertEqual(report.resolution, "2560x1440")
        XCTAssertEqual(report.averageFPS, 60.0, accuracy: 0.1)
        XCTAssertEqual(report.onePercentLowFPS, 60.0, accuracy: 0.1)
        XCTAssertEqual(report.pointOnePercentLowFPS, 60.0, accuracy: 0.1)
        XCTAssertEqual(report.p50FrameMs, 16.667, accuracy: 0.01)
        XCTAssertEqual(report.p95FrameMs, 16.667, accuracy: 0.01)
        XCTAssertEqual(report.p99FrameMs, 16.667, accuracy: 0.01)
        XCTAssertEqual(report.maxFrameMs, 16.667, accuracy: 0.01)
        XCTAssertEqual(report.meanEncodePrepareMs, 0.5, accuracy: 0.01)
        XCTAssertEqual(report.meanEncodeFlushMs, 1.8, accuracy: 0.01)
        XCTAssertEqual(report.meanDrawableBlockMs, 2.0, accuracy: 0.01)
        XCTAssertEqual(report.meanSyncMs, 0.05, accuracy: 0.001)
        XCTAssertEqual(report.meanRenderPasses, 100.0, accuracy: 0.01)
        XCTAssertEqual(report.maxVRAMMB, 2200.0, accuracy: 0.1)
        XCTAssertEqual(report.stutterCountOver33Ms, 0)
        XCTAssertEqual(report.stutterCountOver50Ms, 0)
        XCTAssertEqual(report.malformedRowCount, 0)
        XCTAssertEqual(report.bottleneck, .smooth)
        XCTAssertTrue(report.summary.contains("2560x1440"))
        XCTAssertTrue(report.summary.contains("Smooth"))
    }

    func testGPUBoundDrawableBlockTelemetry() throws {
        var lines = [header]
        var ts = 43.0
        for i in 1...100 {
            let frameMs = (i % 2 == 0) ? 45.0 : 42.0
            let dblkMs = frameMs - 2.5
            lines.append(row(
                ts: ts,
                id: i,
                frameMs: frameMs,
                encodePrepareMs: 0.8,
                encodeFlushMs: frameMs - 1.0,
                drawableBlockMs: dblkMs,
                renderPasses: 124,
                cmdBuffers: 2,
                width: 3840,
                height: 2160,
                vramMB: 3700.5
            ))
            ts += frameMs
        }

        let report = try FrameTelemetryReport.parse(csv: lines.joined(separator: "\n"))
        XCTAssertEqual(report.frameCount, 100)
        XCTAssertEqual(report.resolution, "3840x2160")
        XCTAssertEqual(report.meanFrameMs, 43.5, accuracy: 0.01)
        XCTAssertEqual(report.averageFPS, 1000.0 / 43.5, accuracy: 0.1)
        XCTAssertEqual(report.onePercentLowFPS, 1000.0 / 45.0, accuracy: 0.1)
        XCTAssertEqual(report.meanDrawableBlockMs, 41.0, accuracy: 0.01)
        XCTAssertEqual(report.meanRenderPasses, 124.0, accuracy: 0.01)
        XCTAssertEqual(report.maxVRAMMB, 3700.5, accuracy: 0.1)
        XCTAssertEqual(report.stutterCountOver33Ms, 100)
        XCTAssertEqual(report.stutterCountOver50Ms, 0)
        XCTAssertEqual(report.bottleneck, .gpuBound)
    }

    func testShaderCompileSpikesInEncodePrepareAreClassified() throws {
        var lines = [header]
        var ts = 16.0
        for i in 1...200 {
            let isSpike = (i == 40 || i == 100 || i == 160)
            let frameMs = isSpike ? 85.0 : 16.0
            let prepMs = isSpike ? 68.0 : 0.6
            lines.append(row(
                ts: ts,
                id: i,
                frameMs: frameMs,
                encodePrepareMs: prepMs,
                encodeFlushMs: 1.5,
                drawableBlockMs: 1.2,
                renderPasses: 110,
                width: 2560,
                height: 1440,
                vramMB: 2800.0
            ))
            ts += frameMs
        }

        let report = try FrameTelemetryReport.parse(csv: lines.joined(separator: "\n"))
        XCTAssertEqual(report.frameCount, 200)
        XCTAssertEqual(report.stutterCountOver33Ms, 3)
        XCTAssertEqual(report.stutterCountOver50Ms, 3)
        XCTAssertEqual(report.maxFrameMs, 85.0, accuracy: 0.01)
        XCTAssertEqual(report.maxEncodePrepareMs, 68.0, accuracy: 0.01)
        XCTAssertEqual(report.onePercentLowFPS, 1000.0 / 85.0, accuracy: 0.1)
        XCTAssertEqual(report.pointOnePercentLowFPS, 1000.0 / 85.0, accuracy: 0.1)
        XCTAssertGreaterThan(report.averageFPS, 55.0)
        XCTAssertEqual(report.bottleneck, .shaderCompileStutter)
    }

    func testCPUOrSyncBoundTelemetry() throws {
        var lines = [header]
        var ts = 30.0
        for i in 1...80 {
            lines.append(row(
                ts: ts,
                id: i,
                frameMs: 30.0,
                syncMs: 11.5,
                syncCount: 4,
                encodePrepareMs: 0.7,
                encodeFlushMs: 2.0,
                drawableBlockMs: 1.5,
                renderPasses: 80,
                width: 1920,
                height: 1080,
                vramMB: 1800.0
            ))
            ts += 30.0
        }

        let report = try FrameTelemetryReport.parse(csv: lines.joined(separator: "\n"))
        XCTAssertEqual(report.bottleneck, .cpuOrSyncBound)
        XCTAssertEqual(report.meanSyncMs, 11.5, accuracy: 0.01)
        XCTAssertEqual(report.averageFPS, 1000.0 / 30.0, accuracy: 0.1)
    }

    func testMalformedAndEmptyCSVHandling() throws {
        // Empty input
        XCTAssertThrowsError(try FrameTelemetryReport.parse(csv: ""))
        XCTAssertThrowsError(try FrameTelemetryReport.parse(csv: "   \n\r\n  "))

        // Header only, no frames
        XCTAssertThrowsError(try FrameTelemetryReport.parse(csv: header))

        // Only frame 0 with 0.000 frame_ms
        XCTAssertThrowsError(try FrameTelemetryReport.parse(csv: [header, row(ts: 0.01, id: 0, frameMs: 0.0)].joined(separator: "\n")))

        // Missing required column
        XCTAssertThrowsError(try FrameTelemetryReport.parse(csv: "ts_ms,frame_id,frame_ms\n10.0,1,16.6"))

        // Valid rows mixed with a truncated crash row and non-numeric values
        let mixed = [
            header,
            row(ts: 16.0, id: 1, frameMs: 16.0),
            "32.0,2,16.0,0.0,0.0", // truncated mid-write
            "48.0,3,NaN,0.0,0.0,0,0.0,0.5,1.0,1.0,90,1,2560,1440,2000.0", // NaN
            row(ts: 64.0, id: 4, frameMs: 16.0),
        ].joined(separator: "\n")

        let report = try FrameTelemetryReport.parse(csv: mixed)
        XCTAssertEqual(report.frameCount, 2)
        XCTAssertEqual(report.malformedRowCount, 2)
        XCTAssertEqual(report.bottleneck, .smooth)
    }

    func testParseFileAtRejectsSymlinksAndEnforcesSizeLimit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge-telemetry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("frames.csv")
        let csv = [header, row(ts: 16.6, id: 1, frameMs: 16.6)].joined(separator: "\n")
        try Data(csv.utf8).write(to: file)

        let report = try FrameTelemetryReport.parse(fileAt: file)
        XCTAssertEqual(report.frameCount, 1)

        // Size limit exceeded
        XCTAssertThrowsError(try FrameTelemetryReport.parse(fileAt: file, maxBytes: 10))

        // Symlink rejected
        let link = dir.appendingPathComponent("link.csv")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try FrameTelemetryReport.parse(fileAt: link))
    }

    func testMetalFXUpscalingConfigAppliesAndMergesDXMTConfig() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge-metalfx-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let paths = BridgePaths(root: root)

        let qualityPlan = CommandPlan.wine(paths, arguments: [], metalFX: .quality)
        XCTAssertEqual(qualityPlan.environment["DXMT_METALFX_SPATIAL_SWAPCHAIN"], "1")
        XCTAssertTrue(qualityPlan.environment["DXMT_CONFIG"]?.contains("d3d11.metalSpatialUpscaleFactor=1.5") == true)

        // Merging preserves unrelated DXMT_CONFIG entries and replaces previous upscale factor.
        var env: [String: String] = ["DXMT_CONFIG": "d3d11.preferredMaxFrameRate=60; d3d11.metalSpatialUpscaleFactor=1.25"]
        MetalFXUpscalingConfig.performance.apply(to: &env)
        XCTAssertEqual(env["DXMT_METALFX_SPATIAL_SWAPCHAIN"], "1")
        XCTAssertEqual(env["DXMT_CONFIG"], "d3d11.preferredMaxFrameRate=60;d3d11.metalSpatialUpscaleFactor=2.0")

        // Disabled config leaves environment untouched.
        var untouched: [String: String] = [:]
        MetalFXUpscalingConfig.disabled.apply(to: &untouched)
        XCTAssertNil(untouched["DXMT_METALFX_SPATIAL_SWAPCHAIN"])
        XCTAssertNil(untouched["DXMT_CONFIG"])

        // Validation rejects out-of-range and non-finite factors.
        XCTAssertThrowsError(try MetalFXUpscalingConfig(enabled: true, scaleFactor: 0.5).validated())
        XCTAssertThrowsError(try MetalFXUpscalingConfig(enabled: true, scaleFactor: 5.0).validated())
        XCTAssertThrowsError(try MetalFXUpscalingConfig(enabled: true, scaleFactor: .nan).validated())

        // BridgeSettings persists and validates metalFXUpscaling cleanly.
        let store = BridgeSettingsStore(url: root.appendingPathComponent("settings.json"))
        let saved = BridgeSettings(metalFXUpscaling: .quality)
        try store.save(saved)
        XCTAssertEqual(try store.load().metalFXUpscaling, .quality)
    }

    func testGracefulQuitReturnsFalseImmediatelyForNonGUIProcess() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge-quit-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let process = try ProcessRunner.start(
            CommandPlan(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"], environment: [:]),
            log: dir.appendingPathComponent("sleep.log")
        )
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }

        let start = Date()
        let delivered = SessionManager.requestGracefulQuit(for: process, gracePeriod: 1.5)
        XCTAssertFalse(delivered)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }
}
