import Foundation

public enum ActivitySeverity: String, Codable, CaseIterable {
    case info, warning, error
}

public struct ActivityEvent: Codable, Identifiable, Equatable {
    public let id: UUID
    public let date: Date
    public let operation: String
    public let message: String
    public let severity: ActivitySeverity
    public let gameID: String?
    public let engineID: String?
    public let recovery: String?

    public init(operation: String, message: String, severity: ActivitySeverity = .info,
                gameID: String? = nil, engineID: String? = nil, recovery: String? = nil) {
        id = UUID(); date = Date()
        self.operation = String(operation.prefix(120))
        self.message = String(message.prefix(4000))
        self.severity = severity; self.gameID = gameID; self.engineID = engineID
        self.recovery = recovery.map { String($0.prefix(1000)) }
    }
}

/// Stores application events, never scans Steam or game logs.
public final class ActivityStore {
    public let url: URL
    public let limit: Int
    private let lock = NSLock()

    public init(url: URL, limit: Int = 250) {
        self.url = url; self.limit = max(1, min(limit, 1000))
    }

    public func load() throws -> [ActivityEvent] {
        lock.lock(); defer { lock.unlock() }
        return try read()
    }

    @discardableResult public func append(_ event: ActivityEvent) throws -> [ActivityEvent] {
        lock.lock(); defer { lock.unlock() }
        var events = try read()
        events.insert(event, at: 0)
        events = Array(events.prefix(limit))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(events)
        while data.count > 4 * 1024 * 1024, events.count > 1 {
            events.removeLast(); data = try encoder.encode(events)
        }
        try LocalRecordFiles.write(data, to: url)
        return events
    }

    public func export(to destination: URL, context: [String: String] = [:]) throws {
        guard destination.standardizedFileURL.resolvingSymlinksInPath() != url.standardizedFileURL.resolvingSymlinksInPath() else {
            throw BridgeError("Choose a report destination separate from application history.")
        }
        if FileManager.default.fileExists(atPath: destination.path), FileManager.default.fileExists(atPath: url.path) {
            let source = try FileManager.default.attributesOfItem(atPath: url.path)
            let target = try FileManager.default.attributesOfItem(atPath: destination.path)
            if let sourceID = source[.systemFileNumber] as? NSNumber,
               let targetID = target[.systemFileNumber] as? NSNumber,
               sourceID == targetID, (source[.systemNumber] as? NSNumber) == (target[.systemNumber] as? NSNumber) {
                throw BridgeError("A diagnostic report cannot replace its source history.")
            }
        }
        let events = try load()
        struct ExportEvent: Encodable {
            let date: Date, operation: String, message: String, severity: ActivitySeverity
            let gameID: String?, engineID: String?, recovery: String?
        }
        struct Report: Encodable {
            let schemaVersion: Int, generatedAt: Date, scope: String
            let context: [String: String], events: [ExportEvent]
        }
        let allowedKeys: Set<String> = ["appVersion", "engine", "architecture", "osVersion", "safeMode"]
        let safeContext = context.filter { allowedKeys.contains($0.key) }
            .mapValues { DiagnosticPrivacy.redact(String($0.prefix(200))) }
        let report = Report(schemaVersion: 1, generatedAt: Date(),
                            scope: "GameBridge application events only; no Steam/account/game logs or packet data",
                            context: safeContext, events: events.map {
            ExportEvent(date: $0.date, operation: DiagnosticPrivacy.redact($0.operation),
                        message: DiagnosticPrivacy.redact($0.message), severity: $0.severity,
                        gameID: $0.gameID.map(DiagnosticPrivacy.redact), engineID: $0.engineID.map(DiagnosticPrivacy.redact),
                        recovery: $0.recovery.map(DiagnosticPrivacy.redact))
        })
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try LocalRecordFiles.write(try encoder.encode(report), to: destination)
    }

    private func read() throws -> [ActivityEvent] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try LocalRecordFiles.read(url)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        do { return Array(try decoder.decode([ActivityEvent].self, from: data).prefix(limit)) }
        catch { throw BridgeError("Activity history could not be read and has been preserved: \(url.lastPathComponent).") }
    }
}

public enum DiagnosticPrivacy {
    public static func redact(_ text: String) -> String {
        var value = text.replacingOccurrences(of: NSHomeDirectory(), with: "<home>")
        for pattern in [
            #"(?i)[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,
            #"\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b"#,
            #"(?im)["']?(?:authorization|proxy-authorization|cookie|set-cookie)["']?\s*[:=]\s*(?:"(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*'|[^\r\n,;}]+)"#,
            #"(?i)["'](?:password|passwd|token|secret|access[_-]?(?:key|token)|refresh[_-]?token|id[_-]?token|client[_-]?secret)["']\s*:\s*(?:"(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*')"#,
            #"(?i)\b(?:password|passwd|token|secret|access[_-]?(?:key|token)|refresh[_-]?token|id[_-]?token|client[_-]?secret)\s*[:=]\s*(?:"(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*'|[^\r\n,;}]+)"#,
            #"(?i)\b(?:Bearer|Basic)\s+[A-Z0-9+/_.~=-]+"#
        ] {
            value = value.replacingOccurrences(of: pattern, with: "<redacted>", options: .regularExpression)
        }
        return value
    }
}

/// Small application-owned records. Refuse links and preserve unreadable files.
enum LocalRecordFiles {
    static func read(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true,
              (values.fileSize ?? 0) <= 8 * 1024 * 1024 else {
            throw BridgeError("Refusing an invalid or oversized application record: \(url.lastPathComponent).")
        }
        return try Data(contentsOf: url)
    }

    static func write(_ data: Data, to url: URL) throws {
        guard data.count <= 8 * 1024 * 1024 else { throw BridgeError("The application record exceeds its storage budget.") }
        let parent = url.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: parent.path) {
            let values = try parent.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isSymbolicLink != true, values.isDirectory == true else {
                throw BridgeError("The application record directory is not a regular directory.")
            }
        }
        if FileManager.default.fileExists(atPath: url.path) || (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            _ = try read(url)
        }
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
