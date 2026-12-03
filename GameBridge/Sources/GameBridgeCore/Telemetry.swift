import Foundation
import Darwin

/// A single per-frame telemetry row emitted by DXMT when `DXMT_FRAME_TELEMETRY_PATH` is set.
public struct FrameTelemetrySample: Codable, Equatable, Sendable {
    public let timestampMs: Double
    public let frameID: Int
    public let frameMs: Double
    public let commitMs: Double
    public let syncMs: Double
    public let syncCount: Int
    public let presentLatencyMs: Double
    public let encodePrepareMs: Double
    public let encodeFlushMs: Double
    public let drawableBlockMs: Double
    public let renderPasses: Int
    public let commandBuffers: Int
    public let width: Int
    public let height: Int
    public let vramMB: Double

    public init(timestampMs: Double, frameID: Int, frameMs: Double, commitMs: Double,
                syncMs: Double, syncCount: Int, presentLatencyMs: Double,
                encodePrepareMs: Double, encodeFlushMs: Double, drawableBlockMs: Double,
                renderPasses: Int, commandBuffers: Int, width: Int, height: Int, vramMB: Double) {
        self.timestampMs = timestampMs
        self.frameID = frameID
        self.frameMs = frameMs
        self.commitMs = commitMs
        self.syncMs = syncMs
        self.syncCount = syncCount
        self.presentLatencyMs = presentLatencyMs
        self.encodePrepareMs = encodePrepareMs
        self.encodeFlushMs = encodeFlushMs
        self.drawableBlockMs = drawableBlockMs
        self.renderPasses = renderPasses
        self.commandBuffers = commandBuffers
        self.width = width
        self.height = height
        self.vramMB = vramMB
    }
}

/// Primary performance bottleneck inferred from DXMT per-frame timings.
public enum FrameBottleneck: String, Codable, Equatable, Sendable, CaseIterable {
    case gpuBound
    case shaderCompileStutter
    case cpuOrSyncBound
    case smooth

    public var label: String {
        switch self {
        case .gpuBound: return "GPU-bound"
        case .shaderCompileStutter: return "Shader-compile stutter"
        case .cpuOrSyncBound: return "CPU or sync-bound"
        case .smooth: return "Smooth"
        }
    }
}

/// Aggregated performance summary computed from a DXMT per-frame telemetry CSV log.
public struct FrameTelemetryReport: Codable, Equatable, Sendable {
    public static let expectedColumns = [
        "ts_ms", "frame_id", "frame_ms", "commit_ms", "sync_ms", "sync_count",
        "present_latency_ms", "encode_prepare_ms", "encode_flush_ms",
        "drawable_block_ms", "render_passes", "cmd_buffers", "width", "height", "vram_mb",
    ]

    public let frameCount: Int
    public let durationSeconds: Double
    public let width: Int
    public let height: Int
    public let averageFPS: Double
    public let onePercentLowFPS: Double
    public let pointOnePercentLowFPS: Double
    public let meanFrameMs: Double
    public let p50FrameMs: Double
    public let p95FrameMs: Double
    public let p99FrameMs: Double
    public let maxFrameMs: Double
    public let meanEncodePrepareMs: Double
    public let maxEncodePrepareMs: Double
    public let meanEncodeFlushMs: Double
    public let meanDrawableBlockMs: Double
    public let meanSyncMs: Double
    public let meanRenderPasses: Double
    public let maxVRAMMB: Double
    public let stutterCountOver33Ms: Int
    public let stutterCountOver50Ms: Int
    public let bottleneck: FrameBottleneck
    public let malformedRowCount: Int

    public var resolution: String { "\(width)x\(height)" }

    public var summary: String {
        String(
            format: "%@ | %d frames (%.1fs) | Avg %.1f FPS (1%% low %.1f, 0.1%% low %.1f) | P50 %.1fms P95 %.1fms P99 %.1fms Max %.1fms | prep %.1fms flush %.1fms dblk %.1fms sync %.1fms | passes %.0f | max VRAM %.0f MB | stutters >33.3ms: %d, >50ms: %d | %@",
            resolution, frameCount, durationSeconds, averageFPS, onePercentLowFPS, pointOnePercentLowFPS,
            p50FrameMs, p95FrameMs, p99FrameMs, maxFrameMs,
            meanEncodePrepareMs, meanEncodeFlushMs, meanDrawableBlockMs, meanSyncMs,
            meanRenderPasses, maxVRAMMB, stutterCountOver33Ms, stutterCountOver50Ms, bottleneck.label
        )
    }

    /// Parses DXMT CSV telemetry text and computes an aggregate report.
    public static func parse(csv: String) throws -> FrameTelemetryReport {
        let (samples, malformedRowCount) = try parseSamples(csv: csv)
        return try analyze(samples: samples, malformedRowCount: malformedRowCount)
    }

    /// Reads and parses a bounded regular DXMT CSV telemetry file without following symlinks.
    public static func parse(fileAt url: URL, maxBytes: Int = 64 * 1024 * 1024) throws -> FrameTelemetryReport {
        guard maxBytes > 0 else { throw BridgeError("Telemetry file size limit must be positive.") }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            throw BridgeError("The telemetry log could not be opened as a regular file: \(url.lastPathComponent).")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, (attributes.st_mode & S_IFMT) == S_IFREG,
              attributes.st_size >= 0, attributes.st_size <= Int64(maxBytes) else {
            throw BridgeError("The telemetry log is not a bounded regular file: \(url.lastPathComponent).")
        }
        let data = try handle.readToEnd() ?? Data()
        return try parse(csv: String(decoding: data, as: UTF8.self))
    }

    /// Parses raw DXMT CSV lines into samples, counting and skipping any truncated/malformed data rows.
    public static func parseSamples(csv: String) throws -> (samples: [FrameTelemetrySample], malformedRowCount: Int) {
        let lines = csv.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let headerLine = lines.first else {
            throw BridgeError("The DXMT telemetry CSV is empty.")
        }

        let headers = headerLine.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var columnIndex: [String: Int] = [:]
        for (idx, name) in headers.enumerated() where columnIndex[name] == nil {
            columnIndex[name] = idx
        }
        for required in expectedColumns {
            guard columnIndex[required] != nil else {
                throw BridgeError("The DXMT telemetry CSV header is missing required column '\(required)'.")
            }
        }

        let iTs = columnIndex["ts_ms"]!
        let iFrameID = columnIndex["frame_id"]!
        let iFrameMs = columnIndex["frame_ms"]!
        let iCommitMs = columnIndex["commit_ms"]!
        let iSyncMs = columnIndex["sync_ms"]!
        let iSyncCount = columnIndex["sync_count"]!
        let iPresentLatencyMs = columnIndex["present_latency_ms"]!
        let iEncodePrepareMs = columnIndex["encode_prepare_ms"]!
        let iEncodeFlushMs = columnIndex["encode_flush_ms"]!
        let iDrawableBlockMs = columnIndex["drawable_block_ms"]!
        let iRenderPasses = columnIndex["render_passes"]!
        let iCmdBuffers = columnIndex["cmd_buffers"]!
        let iWidth = columnIndex["width"]!
        let iHeight = columnIndex["height"]!
        let iVramMB = columnIndex["vram_mb"]!
        let requiredMaxIndex = [
            iTs, iFrameID, iFrameMs, iCommitMs, iSyncMs, iSyncCount, iPresentLatencyMs,
            iEncodePrepareMs, iEncodeFlushMs, iDrawableBlockMs, iRenderPasses, iCmdBuffers,
            iWidth, iHeight, iVramMB,
        ].max()!

        var samples: [FrameTelemetrySample] = []
        samples.reserveCapacity(max(0, lines.count - 1))
        var malformedRowCount = 0

        for line in lines.dropFirst() {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count > requiredMaxIndex else {
                malformedRowCount += 1
                continue
            }
            guard let tsMs = parseFiniteDouble(fields[iTs]),
                  let frameID = parseInt(fields[iFrameID]),
                  let frameMs = parseFiniteDouble(fields[iFrameMs]), frameMs >= 0,
                  let commitMs = parseFiniteDouble(fields[iCommitMs]), commitMs >= 0,
                  let syncMs = parseFiniteDouble(fields[iSyncMs]), syncMs >= 0,
                  let syncCount = parseInt(fields[iSyncCount]), syncCount >= 0,
                  let presentLatencyMs = parseFiniteDouble(fields[iPresentLatencyMs]), presentLatencyMs >= 0,
                  let encodePrepareMs = parseFiniteDouble(fields[iEncodePrepareMs]), encodePrepareMs >= 0,
                  let encodeFlushMs = parseFiniteDouble(fields[iEncodeFlushMs]), encodeFlushMs >= 0,
                  let drawableBlockMs = parseFiniteDouble(fields[iDrawableBlockMs]), drawableBlockMs >= 0,
                  let renderPasses = parseInt(fields[iRenderPasses]), renderPasses >= 0,
                  let cmdBuffers = parseInt(fields[iCmdBuffers]), cmdBuffers >= 0,
                  let width = parseInt(fields[iWidth]), width >= 0,
                  let height = parseInt(fields[iHeight]), height >= 0,
                  let vramMB = parseFiniteDouble(fields[iVramMB]), vramMB >= 0 else {
                malformedRowCount += 1
                continue
            }
            samples.append(FrameTelemetrySample(
                timestampMs: tsMs, frameID: frameID, frameMs: frameMs, commitMs: commitMs,
                syncMs: syncMs, syncCount: syncCount, presentLatencyMs: presentLatencyMs,
                encodePrepareMs: encodePrepareMs, encodeFlushMs: encodeFlushMs,
                drawableBlockMs: drawableBlockMs, renderPasses: renderPasses,
                commandBuffers: cmdBuffers, width: width, height: height, vramMB: vramMB
            ))
        }

        return (samples, malformedRowCount)
    }

    /// Computes aggregate metrics and bottleneck classification from parsed telemetry samples.
    public static func analyze(samples: [FrameTelemetrySample], malformedRowCount: Int = 0) throws -> FrameTelemetryReport {
        // DXMT emits frame 0 with frame_ms == 0.000 before the first inter-frame delta exists.
        let timed = samples.filter { $0.frameMs > 0 }
        guard !timed.isEmpty else {
            throw BridgeError("The DXMT telemetry CSV contains no valid timed frames.")
        }

        let count = timed.count
        let countDouble = Double(count)
        let sortedFrameMs = timed.map(\.frameMs).sorted()
        let totalFrameMs = sortedFrameMs.reduce(0, +)
        let meanFrameMs = totalFrameMs / countDouble

        let firstTs = timed.first!.timestampMs
        let lastTs = timed.last!.timestampMs
        let durationSeconds: Double
        if count >= 2, lastTs > firstTs {
            durationSeconds = (lastTs - firstTs) / 1000.0
        } else {
            durationSeconds = totalFrameMs / 1000.0
        }

        let averageFPS = 1000.0 / meanFrameMs
        let onePercentLowFPS = lowFPS(sortedFrameMs: sortedFrameMs, fraction: 0.01)
        let pointOnePercentLowFPS = lowFPS(sortedFrameMs: sortedFrameMs, fraction: 0.001)

        let p50FrameMs = percentile(sortedFrameMs, p: 0.50)
        let p95FrameMs = percentile(sortedFrameMs, p: 0.95)
        let p99FrameMs = percentile(sortedFrameMs, p: 0.99)
        let maxFrameMs = sortedFrameMs.last!

        let sortedEncodePrepare = timed.map(\.encodePrepareMs).sorted()
        let meanEncodePrepareMs = sortedEncodePrepare.reduce(0, +) / countDouble
        let p95EncodePrepareMs = percentile(sortedEncodePrepare, p: 0.95)
        let maxEncodePrepareMs = sortedEncodePrepare.last!

        let meanEncodeFlushMs = timed.reduce(0.0) { $0 + $1.encodeFlushMs } / countDouble
        let meanDrawableBlockMs = timed.reduce(0.0) { $0 + $1.drawableBlockMs } / countDouble
        let meanSyncMs = timed.reduce(0.0) { $0 + $1.syncMs } / countDouble
        let meanRenderPasses = timed.reduce(0.0) { $0 + Double($1.renderPasses) } / countDouble
        let maxVRAMMB = samples.map(\.vramMB).max() ?? 0

        let stutterCountOver33Ms = timed.reduce(0) { $0 + ($1.frameMs > 33.3 ? 1 : 0) }
        let stutterCountOver50Ms = timed.reduce(0) { $0 + ($1.frameMs > 50.0 ? 1 : 0) }

        let (width, height) = dominantResolution(in: timed)
        let bottleneck = classifyBottleneck(
            frameCount: count,
            meanFrameMs: meanFrameMs,
            p95FrameMs: p95FrameMs,
            p99FrameMs: p99FrameMs,
            meanEncodePrepareMs: meanEncodePrepareMs,
            p95EncodePrepareMs: p95EncodePrepareMs,
            maxEncodePrepareMs: maxEncodePrepareMs,
            meanDrawableBlockMs: meanDrawableBlockMs,
            stutterCountOver33Ms: stutterCountOver33Ms,
            stutterCountOver50Ms: stutterCountOver50Ms
        )

        return FrameTelemetryReport(
            frameCount: count,
            durationSeconds: durationSeconds,
            width: width,
            height: height,
            averageFPS: averageFPS,
            onePercentLowFPS: onePercentLowFPS,
            pointOnePercentLowFPS: pointOnePercentLowFPS,
            meanFrameMs: meanFrameMs,
            p50FrameMs: p50FrameMs,
            p95FrameMs: p95FrameMs,
            p99FrameMs: p99FrameMs,
            maxFrameMs: maxFrameMs,
            meanEncodePrepareMs: meanEncodePrepareMs,
            maxEncodePrepareMs: maxEncodePrepareMs,
            meanEncodeFlushMs: meanEncodeFlushMs,
            meanDrawableBlockMs: meanDrawableBlockMs,
            meanSyncMs: meanSyncMs,
            meanRenderPasses: meanRenderPasses,
            maxVRAMMB: maxVRAMMB,
            stutterCountOver33Ms: stutterCountOver33Ms,
            stutterCountOver50Ms: stutterCountOver50Ms,
            bottleneck: bottleneck,
            malformedRowCount: malformedRowCount
        )
    }

    private static func classifyBottleneck(
        frameCount: Int,
        meanFrameMs: Double,
        p95FrameMs: Double,
        p99FrameMs: Double,
        meanEncodePrepareMs: Double,
        p95EncodePrepareMs: Double,
        maxEncodePrepareMs: Double,
        meanDrawableBlockMs: Double,
        stutterCountOver33Ms: Int,
        stutterCountOver50Ms: Int
    ) -> FrameBottleneck {
        let gpuDominated = meanDrawableBlockMs >= meanFrameMs * 0.45 || meanDrawableBlockMs >= 12.0
        let hasShaderSpikes = (maxEncodePrepareMs >= 15.0 || p95EncodePrepareMs >= 8.0 || meanEncodePrepareMs >= 6.0)
            && (stutterCountOver33Ms > 0 || p99FrameMs >= 33.3)

        if hasShaderSpikes && !gpuDominated {
            return .shaderCompileStutter
        }
        if (meanFrameMs > 18.0 || p95FrameMs > 25.0) && gpuDominated {
            return .gpuBound
        }
        let stutterRatio = Double(stutterCountOver33Ms) / Double(max(1, frameCount))
        if meanFrameMs > 18.0 || p95FrameMs > 25.0 || stutterCountOver50Ms > 0 || stutterRatio >= 0.02 {
            return .cpuOrSyncBound
        }
        return .smooth
    }

    private static func lowFPS(sortedFrameMs: [Double], fraction: Double) -> Double {
        let tailCount = max(1, Int(ceil(Double(sortedFrameMs.count) * fraction)))
        let slowest = sortedFrameMs.suffix(tailCount)
        let meanSlowest = slowest.reduce(0, +) / Double(slowest.count)
        return 1000.0 / meanSlowest
    }

    private static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return sorted[0] }
        let clamped = min(max(p, 0), 1)
        let position = clamped * Double(sorted.count - 1)
        let lower = Int(floor(position))
        let upper = Int(ceil(position))
        if lower == upper { return sorted[lower] }
        let weight = position - Double(lower)
        return sorted[lower] * (1.0 - weight) + sorted[upper] * weight
    }

    private static func dominantResolution(in samples: [FrameTelemetrySample]) -> (Int, Int) {
        struct Resolution: Hashable { let width: Int; let height: Int }
        var counts: [Resolution: (count: Int, lastIndex: Int)] = [:]
        for (idx, sample) in samples.enumerated() where sample.width > 0 && sample.height > 0 {
            let key = Resolution(width: sample.width, height: sample.height)
            counts[key] = ((counts[key]?.count ?? 0) + 1, idx)
        }
        if let best = counts.max(by: { lhs, rhs in
            lhs.value.count == rhs.value.count ? lhs.value.lastIndex < rhs.value.lastIndex : lhs.value.count < rhs.value.count
        }) {
            return (best.key.width, best.key.height)
        }
        return (samples.last?.width ?? 0, samples.last?.height ?? 0)
    }

    private static func parseFiniteDouble(_ field: Substring) -> Double? {
        guard let value = Double(field.trimmingCharacters(in: .whitespaces)), value.isFinite else { return nil }
        return value
    }

    private static func parseInt(_ field: Substring) -> Int? {
        Int(field.trimmingCharacters(in: .whitespaces))
    }
}
