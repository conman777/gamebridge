import Foundation
#if canImport(AppKit)
import AppKit
#endif

public enum SessionState: String, Codable {
    case launchRequested, launcherActive, handoffPending, running, stopping, ended, failed, unverified
    public var isActive: Bool { ![SessionState.ended, .failed].contains(self) }
    public var label: String {
        switch self {
        case .launchRequested: return "Launch requested"
        case .launcherActive: return "Launcher active"
        case .handoffPending: return "Steam handoff; game state unconfirmed"
        case .running: return "Game running"
        case .stopping: return "Stopping owned launcher"
        case .ended: return "Tracking ended"
        case .failed: return "Launch failed"
        case .unverified: return "Session state needs confirmation"
        }
    }
}

public enum SessionKind: String, Codable { case game, auxiliary }

public struct GameSession: Codable, Identifiable, Equatable {
    public let id: UUID
    public let gameID: String, title: String
    public let kind: SessionKind?
    public let providerID: String?
    public let prefix: String
    public var state: SessionState
    public var launcherPID: Int32
    public let createdAt: Date
    public var updatedAt: Date
    public var message: String
    public var logBasename: String?
    public var isActive: Bool { state.isActive }
    public var isGameSession: Bool { kind != .auxiliary }

    public init(id: UUID, gameID: String, title: String, providerID: String?, prefix: String,
                state: SessionState, launcherPID: Int32, createdAt: Date, updatedAt: Date,
                message: String, kind: SessionKind? = nil, logBasename: String? = nil) {
        self.id = id; self.gameID = gameID; self.title = title; self.providerID = providerID
        self.prefix = prefix; self.state = state; self.launcherPID = launcherPID
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.message = message; self.kind = kind
        self.logBasename = logBasename
    }
}

public enum SteamOpenRequest {
    case reserved(GameSession)
    case activateLauncher(Process)
}

/// Tracks exact Foundation child handles. Persisted PIDs are never adopted or signalled.
/// Steam's successful handoff is deliberately not interpreted as a running game.
public final class SessionManager {
    public static let programTitle = "Standalone program"
    public let url: URL
    private var records: [GameSession] = []
    private var launches: [UUID: ManagedLaunch] = [:]
    private let lock = NSLock()
    public var sessions: [GameSession] {
        lock.lock(); defer { lock.unlock() }; return records
    }

    private var recoveredHistory: URL?
    public var recoveredHistoryURL: URL? {
        lock.lock(); defer { lock.unlock() }; return recoveredHistory
    }

    public init(url: URL) { self.url = url }

    public func hasActiveSession(gameID: String) -> Bool {
        hasBlockingSession(gameID: gameID)
    }

    public func hasBlockingSession() -> Bool { hasBlockingSession(gameID: nil) }

    private func hasBlockingSession(gameID: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        try? reconcile()
        return records.contains { blocksRetry($0) && (gameID == nil || $0.gameID == gameID) }
    }

    public func canStop(sessionID: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return launches[sessionID]?.process.isRunning == true
    }

    /// Reserve and persist before starting any child.
    @discardableResult public func reserve(profile: GameProfile, providerID: String?, prefix: URL) throws -> GameSession {
        lock.lock(); defer { lock.unlock() }
        try reconcile()
        let prefixPath = try EngineProvider.canonicalPlannedPath(prefix)
        return try reserveLocked(gameID: profile.id, title: profile.title, kind: .game,
                                 providerID: providerID, prefixPath: prefixPath)
    }

    @discardableResult public func reserveAuxiliary(title: String, providerID: String?, prefix: URL) throws -> GameSession {
        lock.lock(); defer { lock.unlock() }
        try reconcile()
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 512, !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw BridgeError("The operation title is invalid.")
        }
        let prefixPath = try EngineProvider.canonicalPlannedPath(prefix)
        return try reserveLocked(gameID: "", title: title, kind: .auxiliary,
                                 providerID: providerID, prefixPath: prefixPath)
    }

    public func requestOpenSteam(providerID: String?, prefix: URL) throws -> SteamOpenRequest {
        lock.lock(); defer { lock.unlock() }
        try reconcile()
        let prefixPath = try EngineProvider.canonicalPlannedPath(prefix)
        for record in records where !record.isGameSession && record.prefix == prefixPath && record.providerID == providerID {
            guard record.title == "Open Steam" || record.title == "Install Steam",
                  let process = launches[record.id]?.process, process.isRunning,
                  isSteamClient(process) else { continue }
            return .activateLauncher(process)
        }
        return .reserved(try reserveLocked(gameID: "", title: "Open Steam", kind: .auxiliary,
                                           providerID: providerID, prefixPath: prefixPath))
    }

    public func requireExclusivePrefix(for session: GameSession) throws {
        lock.lock(); defer { lock.unlock() }
        try reconcile()
        guard !records.contains(where: { $0.id != session.id && $0.prefix == session.prefix && blocksRetry($0) }) else {
            throw BridgeError("Wait for active launchers in this Steam environment to finish before repairing it.")
        }
    }

    private func blocksRetry(_ record: GameSession) -> Bool {
        if let launch = launches[record.id] { return launch.process.isRunning }
        return record.isActive && record.state != .unverified && record.state != .handoffPending
    }

    private func isSteamClient(_ process: Process) -> Bool {
        process.arguments?.first?.hasSuffix("/Steam/steam.exe") == true
    }

    private func mutatesPrefix(_ record: GameSession) -> Bool {
        guard !record.isGameSession else { return false }
        if record.title == "Prepare Steam environment" { return true }
        return record.title == "Install Steam" && launches[record.id].map { isSteamClient($0.process) } != true
    }

    private func reserveLocked(gameID: String, title: String, kind: SessionKind,
                               providerID: String?, prefixPath: String) throws -> GameSession {
        let now = Date()
        let record = GameSession(id: UUID(), gameID: gameID, title: title, providerID: providerID, prefix: prefixPath,
                                 state: .launchRequested, launcherPID: 0, createdAt: now, updatedAt: now,
                                 message: "Request reserved; no external process has started.", kind: kind)
        let superseded = try validateReservation(record)
        try insert(record, superseding: superseded)
        return record
    }

    private func validateReservation(_ request: GameSession) throws -> [Int] {
        var superseded: [Int] = []
        for index in records.indices where records[index].isActive {
            let record = records[index]
            let samePrefix = try EngineProvider.canonicalPlannedPath(URL(fileURLWithPath: record.prefix)) == request.prefix
            let sameRequest = record.isGameSession == request.isGameSession && (request.isGameSession
                ? record.gameID == request.gameID : samePrefix && record.title == request.title)
            if samePrefix && record.providerID != request.providerID {
                throw BridgeError("The selected prefix has an unresolved session using a different engine.")
            }
            if blocksRetry(record) {
                if sameRequest {
                    throw BridgeError("A request for \(request.title) already has an active launcher or reservation.")
                }
                if samePrefix && (mutatesPrefix(record) || mutatesPrefix(request)) {
                    throw BridgeError("Wait for the active operation in this Steam environment to finish.")
                }
            } else if sameRequest {
                superseded.append(index)
            }
        }
        guard records.lazy.filter({ self.blocksRetry($0) }).count < 200 else {
            throw BridgeError("Resolve older active sessions before adding another request.")
        }
        return superseded
    }

    private func insert(_ record: GameSession, superseding indices: [Int]) throws {
        let previous = records
        for index in indices {
            records[index].state = .ended
            records[index].updatedAt = record.createdAt
            records[index].message = "A newer request replaced this tracking record. Steam state is unconfirmed."
        }
        records.insert(record, at: 0)
        do { try persist() } catch { records = previous; throw error }
    }

    @discardableResult public func registerAuxiliary(launch: ManagedLaunch, reservationID: UUID) throws -> GameSession {
        lock.lock(); defer { lock.unlock() }
        try loadIfNeeded()
        guard let index = records.firstIndex(where: { $0.id == reservationID }), !records[index].isGameSession,
              records[index].state == .launchRequested, records[index].launcherPID == 0,
              launch.process.processIdentifier > 0 else { throw BridgeError("The Steam operation reservation is invalid.") }
        records[index].logBasename = Self.safeLogBasename(launch.log.lastPathComponent)
        records[index].launcherPID = launch.process.processIdentifier
        records[index].state = launch.process.isRunning ? .launcherActive : .launchRequested
        records[index].updatedAt = Date()
        records[index].message = records[index].title == Self.programTitle
            ? "Windows program launcher recorded."
            : "Owned launcher recorded. Steam or installation completion remains unconfirmed."
        launches[reservationID] = launch
        try persist()
        return records[index]
    }

    @discardableResult public func register(_ launch: ManagedLaunch, profile: GameProfile,
                                           providerID: String?, prefix: URL, reservationID: UUID? = nil) throws -> GameSession {
        lock.lock(); defer { lock.unlock() }
        try reconcile()
        let prefixPath = try EngineProvider.canonicalPlannedPath(prefix)
        guard launch.process.processIdentifier > 0 else { throw BridgeError("Cannot track a launcher that has not started.") }
        let now = Date()
        if let reservationID {
            guard let index = records.firstIndex(where: { $0.id == reservationID }),
                  records[index].state == .launchRequested, records[index].launcherPID == 0,
                  records[index].isGameSession,
                  records[index].gameID == profile.id, records[index].providerID == providerID,
                  records[index].prefix == prefixPath else { throw BridgeError("The launch reservation does not match the selected game and engine.") }
            records[index].logBasename = Self.safeLogBasename(launch.log.lastPathComponent)
            records[index].launcherPID = launch.process.processIdentifier
            records[index].state = launch.process.isRunning ? .launcherActive : .launchRequested
            records[index].updatedAt = now
            records[index].message = "Launch request recorded. Actual gameplay has not been confirmed."
            launches[reservationID] = launch
            try persist()
            return records[index]
        }
        let record = GameSession(id: UUID(), gameID: profile.id, title: profile.title,
                                 providerID: providerID, prefix: prefixPath,
                                 state: launch.process.isRunning ? .launcherActive : .launchRequested,
                                 launcherPID: launch.process.processIdentifier, createdAt: now, updatedAt: now,
                                 message: "Launch request recorded. Actual gameplay has not been confirmed.",
                                 logBasename: Self.safeLogBasename(launch.log.lastPathComponent))
        let superseded = try validateReservation(record)
        for index in superseded {
            records[index].state = .ended
            records[index].updatedAt = now
            records[index].message = "A newer request replaced this tracking record. Steam state is unconfirmed."
        }
        records.insert(record, at: 0)
        launches[record.id] = launch
        // Keep ownership even if the disk fills after the child has started.
        // A persistence failure must not strand an untracked live launcher.
        try persist()
        return record
    }

    public static func safeLogBasename(_ name: String) -> String? {
        guard name.hasSuffix(".log"), name.utf8.count <= 255,
              !name.contains("/"), !name.contains("\\"), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return name
    }

    public func recordLaunchFailure(sessionID: UUID, error: Error) throws {
        try recordLaunchFailure(sessionID: sessionID, message: error.localizedDescription, log: (error as? LoggedProcessError)?.log)
    }

    public func recordLaunchFailure(sessionID: UUID, message: String, log: URL? = nil) throws {
        lock.lock(); defer { lock.unlock() }
        guard let index = records.firstIndex(where: { $0.id == sessionID }),
              records[index].state == .launchRequested, launches[sessionID] == nil else { return }
        records[index].state = .failed; records[index].updatedAt = Date()
        records[index].message = String(message.prefix(2000))
        records[index].logBasename = log.flatMap { Self.safeLogBasename($0.lastPathComponent) }
        try persist()
    }

    public func refresh() throws {
        lock.lock(); defer { lock.unlock() }
        try reconcile()
    }

    private func reconcile() throws {
        try loadIfNeeded()
        var changed = false
        for index in records.indices {
            let id = records[index].id
            guard let launch = launches[id], !launch.process.isRunning else { continue }
            launches.removeValue(forKey: id)
            guard records[index].state == .launcherActive || records[index].state == .launchRequested else { continue }
            if !records[index].isGameSession, launch.process.terminationReason == .exit,
               launch.process.terminationStatus == 42,
               isSteamClient(launch.process),
               ProcessRunner.logTail(launch.log, maxBytes: 256 * 1024).contains("Update complete, launching Steam...") {
                records[index].state = .handoffPending
                records[index].message = "Steam completed its update and restarted. Client readiness is unconfirmed."
            } else if !records[index].isGameSession, records[index].title == Self.programTitle,
                      launch.process.terminationStatus == 0 {
                records[index].state = .ended
                records[index].message = "The Windows program launcher exited successfully."
            } else if launch.process.terminationStatus == 0 {
                records[index].state = .handoffPending
                records[index].message = records[index].isGameSession
                    ? "Steam accepted the launch request. Game state is unconfirmed."
                    : "The launcher exited successfully. Steam or installation may continue in another process."
            } else {
                records[index].state = .failed
                records[index].message = String((launch.failure ?? "The owned launcher failed.").prefix(2000))
            }
            records[index].updatedAt = Date()
            changed = true
        }
        if changed || needsPersistence { try persist() }
    }

    /// Requests a graceful Cocoa quit (`NSRunningApplication.terminate()`) before falling
    /// back to POSIX `SIGTERM`. Sending `SIGTERM` directly to a fullscreen Wine/macdrv
    /// process aborts before AppKit tears down its macOS Fullscreen Space, which can leave
    /// an orphaned black `WindowManager Fullscreen Backdrop` Space on that display.
    /// Returns `true` if a GUI quit request was delivered to the process.
    @discardableResult
    public static func requestGracefulQuit(for process: Process, gracePeriod: TimeInterval = 1.5) -> Bool {
        guard process.isRunning else { return false }
        #if canImport(AppKit)
        let pid = process.processIdentifier
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid),
              app.activationPolicy != .prohibited,
              app.terminate() else {
            return false
        }
        let deadline = Date().addingTimeInterval(max(0, gracePeriod))
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        return true
        #else
        return false
        #endif
    }

    /// Stops only an exact child this instance created. This never kills a prefix
    /// server or a borrowed Steam/game session, and cannot stop a forwarded game.
    /// Attempts a graceful AppKit quit first for GUI processes so fullscreen macOS
    /// Spaces tear down cleanly before falling back to `SIGTERM`.
    public func stop(sessionID: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        guard let index = records.firstIndex(where: { $0.id == sessionID }),
              let launch = launches[sessionID], launch.process.isRunning else {
            throw BridgeError("No live owned launcher is available to stop. Game state must be confirmed in Steam.")
        }
        records[index].state = .stopping; records[index].updatedAt = Date()
        // Receipt failure cannot prevent stopping an exact live child we own.
        try? persist()
        Self.requestGracefulQuit(for: launch.process, gracePeriod: 1.5)
        if launch.process.isRunning {
            launch.process.terminate()
            let deadline = Date().addingTimeInterval(2)
            while launch.process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        }
        if launch.process.isRunning {
            records[index].state = .unverified
            records[index].message = "The owned launcher did not finish after the stop request. No other process was terminated."
            records[index].updatedAt = Date(); try? persist()
            throw BridgeError(records[index].message)
        }
        launch.process.waitUntilExit()
        records[index].state = .unverified
        records[index].message = "The owned launcher ended. A forwarded Steam/game session has not been stopped or verified."
        records[index].updatedAt = Date(); try persist()
    }

    /// Explicitly forgets tracking after the user has checked their game. No process action.
    public func finishTracking(sessionID: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        try loadIfNeeded()
        guard let index = records.firstIndex(where: { $0.id == sessionID }) else { return }
        guard launches[sessionID]?.process.isRunning != true else {
            throw BridgeError("The owned launcher is still active; stop it before finishing tracking.")
        }
        records[index].state = .ended; records[index].updatedAt = Date()
        records[index].message = "Tracking ended by the user. This does not verify game exit or gameplay."
        try persist(); launches.removeValue(forKey: sessionID)
    }

    private var loaded = false
    private var needsPersistence = false
    private func loadIfNeeded() throws {
        guard !loaded else { return }
        if FileManager.default.fileExists(atPath: url.path)
            || (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            let data = try LocalRecordFiles.read(url)
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            do {
                let decoded = try decoder.decode([GameSession].self, from: data)
                guard decoded.count <= 1000, Set(decoded.map(\.id)).count == decoded.count,
                      decoded.allSatisfy({ $0.title.utf8.count <= 512 && $0.prefix.hasPrefix("/") && $0.prefix.utf8.count <= 16_384
                          && $0.message.count <= 4000 && $0.launcherPID >= 0
                          && (!$0.isGameSession || !$0.gameID.isEmpty) }) else { throw BridgeError("Invalid session records.") }
                records = decoded
            } catch {
                let backup = url.deletingLastPathComponent().appendingPathComponent("sessions.corrupt-\(UUID()).json")
                try LocalRecordFiles.write(data, to: backup)
                try LocalRecordFiles.write(Data("[]".utf8), to: url)
                recoveredHistory = backup
            }
            for index in records.indices where records[index].isActive && records[index].state != .handoffPending {
                records[index].state = .unverified
                records[index].message = "This record is from an earlier app session. Steam state is unconfirmed."
            }
        }
        loaded = true
    }

    private func persist() throws {
        needsPersistence = true
        let ordered = records.sorted { $0.createdAt > $1.createdAt }
        let active = ordered.filter { blocksRetry($0) }
        let history = ordered.filter { !blocksRetry($0) }.prefix(100)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try LocalRecordFiles.write(try encoder.encode((active + history).sorted { $0.createdAt > $1.createdAt }), to: url)
        needsPersistence = false
    }
}
