import XCTest
@testable import GameBridgeCore

final class SessionTests: XCTestCase {
    func receiptURL() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gamebridge-sessions-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("sessions.json")
    }

    func testPassiveEmptyRefreshDoesNotCreateARecordOrDirectory() throws {
        let url = receiptURL()
        let manager = SessionManager(url: url)
        try manager.refresh()
        XCTAssertEqual(manager.sessions, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    func testChildExitNotificationAllowsSessionUpdateWithoutLibraryPolling() async throws {
        let url = receiptURL()
        let manager = SessionManager(url: url)
        let process = try ProcessRunner.start(CommandPlan(executable: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["1"], environment: [:]), log: url.deletingLastPathComponent().appendingPathComponent("child.log"))
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        let exited = expectation(forNotification: ProcessRunner.didExitNotification, object: process)
        let session = try manager.register(ManagedLaunch(process: process, log: url.deletingLastPathComponent().appendingPathComponent("child.log")),
            profile: .cs2, providerID: "fixture", prefix: URL(fileURLWithPath: "/synthetic-prefix"))
        await fulfillment(of: [exited], timeout: 10)
        try manager.refresh()
        XCTAssertEqual(manager.sessions.first(where: { $0.id == session.id })?.state, .handoffPending)
        XCTAssertFalse(manager.canStop(sessionID: session.id))
    }

    func testReopenedReceiptsNeverAdoptOrSignalTheRecordedPID() throws {
        let url = receiptURL()
        let record = GameSession(id: UUID(), gameID: "730", title: "Synthetic", providerID: "fixture",
                                 prefix: "/synthetic-prefix", state: .running, launcherPID: getpid(),
                                 createdAt: Date(), updatedAt: Date(), message: "previous session")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode([record]).write(to: url)
        let manager = SessionManager(url: url)
        try manager.refresh()
        XCTAssertEqual(manager.sessions.first?.state, .unverified)
        XCTAssertFalse(manager.hasActiveSession(gameID: "730"))
        XCTAssertFalse(manager.canStop(sessionID: record.id))
        XCTAssertThrowsError(try manager.stop(sessionID: record.id))
        try manager.finishTracking(sessionID: record.id)
        XCTAssertEqual(manager.sessions.first?.state, .ended)
        XCTAssertFalse(manager.hasActiveSession(gameID: "730"))
    }

    func testCorruptReceiptsArePreservedAndResetBeforeRetry() throws {
        let url = receiptURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data("unreadable historical session".utf8)
        try bytes.write(to: url)
        let manager = SessionManager(url: url)
        try manager.refresh()
        XCTAssertTrue(manager.sessions.isEmpty)
        let backup = try XCTUnwrap(manager.recoveredHistoryURL)
        XCTAssertNotEqual(backup, url)
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String], [])
        let retry = try manager.reserve(profile: .cs2, providerID: "fixture", prefix: URL(fileURLWithPath: "/synthetic-prefix"))
        let reopened = SessionManager(url: url)
        try reopened.refresh()
        XCTAssertEqual(reopened.sessions.first?.id, retry.id)
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
    }

    func testReservationsRejectDuplicatesAndEngineMixingBeforeAnyLaunch() throws {
        let manager = SessionManager(url: receiptURL())
        let prefix = URL(fileURLWithPath: "/synthetic-prefix")
        let reservation = try manager.reserve(profile: .cs2, providerID: "first", prefix: prefix)
        XCTAssertEqual(reservation.launcherPID, 0)
        XCTAssertThrowsError(try manager.reserve(profile: .cs2, providerID: "first", prefix: prefix))
        let other = try GameProfile(steamID: "1", title: "Different fixture")
        XCTAssertThrowsError(try manager.reserve(profile: other, providerID: "other-engine", prefix: prefix))
        try manager.recordLaunchFailure(sessionID: reservation.id, message: "Synthetic pre-launch failure")
        XCTAssertFalse(manager.hasActiveSession(gameID: "730"))
        XCTAssertNoThrow(try manager.reserve(profile: .cs2, providerID: "first", prefix: prefix))
    }

    func testAuxiliaryReservationsPersistWithoutPretendingToBeAGame() throws {
        let url = receiptURL(), prefix = URL(fileURLWithPath: "/synthetic-prefix")
        let manager = SessionManager(url: url)
        let request = try manager.reserveAuxiliary(title: "Open Steam", providerID: "fixture", prefix: prefix)
        XCTAssertFalse(request.isGameSession)
        XCTAssertEqual(request.gameID, "")
        XCTAssertEqual(request.launcherPID, 0)
        XCTAssertThrowsError(try manager.reserveAuxiliary(title: "Open Steam", providerID: "fixture", prefix: prefix))
        XCTAssertThrowsError(try manager.reserve(profile: .cs2, providerID: "other", prefix: prefix))
        let reopened = SessionManager(url: url)
        try reopened.refresh()
        XCTAssertEqual(reopened.sessions.first?.state, .unverified)
        XCTAssertFalse(reopened.canStop(sessionID: request.id))
        XCTAssertFalse(reopened.hasBlockingSession())
        XCTAssertNoThrow(try reopened.reserveAuxiliary(title: "Open Steam", providerID: "fixture", prefix: prefix))
        XCTAssertEqual(reopened.sessions.first(where: { $0.id == request.id })?.state, .ended)
    }

    func testOpenSteamCanRetrySuccessfulHandoffAfterRestart() throws {
        let url = receiptURL(), prefix = URL(fileURLWithPath: "/synthetic-prefix")
        let manager = SessionManager(url: url)
        let request = try manager.reserveAuxiliary(title: "Open Steam", providerID: "fixture", prefix: prefix)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        _ = try manager.registerAuxiliary(launch: ManagedLaunch(process: process, log: url), reservationID: request.id)
        process.waitUntilExit()
        try manager.refresh()
        XCTAssertEqual(manager.sessions.first?.state, .handoffPending)

        let reopened = SessionManager(url: url)
        XCTAssertThrowsError(try reopened.reserveAuxiliary(title: "Open Steam", providerID: "other", prefix: prefix))
        let retry = try reopened.reserveAuxiliary(title: "Open Steam", providerID: "fixture", prefix: prefix)
        XCTAssertEqual(reopened.sessions.first?.id, retry.id)
        XCTAssertEqual(reopened.sessions.first(where: { $0.id == request.id })?.state, .ended)
    }

    func testGameAndInstallRetryImmediatelyAfterOwnedChildExits() throws {
        let url = receiptURL(), prefix = URL(fileURLWithPath: "/synthetic-prefix")
        let manager = SessionManager(url: url)
        let game = try manager.reserve(profile: .cs2, providerID: "fixture", prefix: prefix)
        let installTitle = "Manage Steam installation (app 730)"
        let install = try manager.reserveAuxiliary(title: installTitle, providerID: "fixture", prefix: prefix)
        let log = url.deletingLastPathComponent().appendingPathComponent("handoff.log")
        let launch = { () throws -> ManagedLaunch in
            let process = try ProcessRunner.start(CommandPlan(executable: URL(fileURLWithPath: "/usr/bin/true"),
                arguments: [], environment: [:]), log: log)
            process.waitUntilExit()
            return ManagedLaunch(process: process, log: log)
        }
        _ = try manager.register(launch(), profile: .cs2, providerID: "fixture", prefix: prefix, reservationID: game.id)
        _ = try manager.registerAuxiliary(launch: launch(), reservationID: install.id)

        let retry = try manager.reserve(profile: .cs2, providerID: "fixture", prefix: prefix)
        let manageRetry = try manager.reserveAuxiliary(title: installTitle, providerID: "fixture", prefix: prefix)
        XCTAssertEqual(manager.sessions.first(where: { $0.id == game.id })?.state, .ended)
        XCTAssertEqual(manager.sessions.first(where: { $0.id == install.id })?.state, .ended)

        let reopened = SessionManager(url: url)
        try reopened.refresh()
        XCTAssertFalse(reopened.hasBlockingSession())
        XCTAssertNoThrow(try reopened.reserve(profile: .cs2, providerID: "fixture", prefix: prefix))
        XCTAssertNoThrow(try reopened.reserveAuxiliary(title: installTitle, providerID: "fixture", prefix: prefix))
        XCTAssertEqual(reopened.sessions.first(where: { $0.id == retry.id })?.state, .ended)
        XCTAssertEqual(reopened.sessions.first(where: { $0.id == manageRetry.id })?.state, .ended)
    }

    func testOpenSteamReturnsExactOwnedClientAndBlocksWhilePrefixIsBeingMutated() throws {
        let url = receiptURL(), prefix = URL(fileURLWithPath: "/synthetic-prefix")
        let manager = SessionManager(url: url)
        let setup = try manager.reserveAuxiliary(title: "Prepare Steam environment", providerID: "fixture", prefix: prefix)
        XCTAssertThrowsError(try manager.requestOpenSteam(providerID: "fixture", prefix: prefix))
        try manager.finishTracking(sessionID: setup.id)

        guard case .reserved(let request) = try manager.requestOpenSteam(providerID: "fixture", prefix: prefix) else {
            return XCTFail("Expected a new reservation.")
        }
        let log = url.deletingLastPathComponent().appendingPathComponent("client.log")
        let script = url.deletingLastPathComponent().appendingPathComponent("fixture")
        try Data("#!/bin/sh\nexec /bin/sleep 5\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let process = try ProcessRunner.start(CommandPlan(executable: script, arguments: ["/fixture/Steam/steam.exe"], environment: [:]), log: log)
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        _ = try manager.registerAuxiliary(launch: ManagedLaunch(process: process, log: log), reservationID: request.id)
        guard case .activateLauncher(let owned) = try manager.requestOpenSteam(providerID: "fixture", prefix: prefix) else {
            return XCTFail("Expected to reuse the owned process.")
        }
        XCTAssertTrue(owned === process)
        XCTAssertEqual(manager.sessions.filter { $0.title == "Open Steam" }.count, 1)
    }

    func testOwnedFailureIsReconciledAndPersistsItsBoundedLogSummary() throws {
        let url = receiptURL(), prefix = URL(fileURLWithPath: "/synthetic-prefix")
        let manager = SessionManager(url: url)
        let reservation = try manager.reserve(profile: .cs2, providerID: "fixture", prefix: prefix)
        let log = url.deletingLastPathComponent().appendingPathComponent("launcher-failure.log")
        let process = try ProcessRunner.start(CommandPlan(executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf '%2500s' ''; echo 'terminal fixture error'; exit 9"], environment: [:]), log: log)
        process.waitUntilExit()
        _ = try manager.register(ManagedLaunch(process: process, log: log), profile: .cs2,
                                 providerID: "fixture", prefix: prefix, reservationID: reservation.id)
        XCTAssertFalse(manager.hasActiveSession(gameID: GameProfile.cs2.id))
        let reopened = SessionManager(url: url)
        try reopened.refresh()
        let failed = try XCTUnwrap(reopened.sessions.first)
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.logBasename, log.lastPathComponent)
        XCTAssertLessThanOrEqual(failed.message.count, 2000)
        XCTAssertTrue(failed.message.contains("terminal fixture error"))
    }

    func testSteamBootstrapRestartRequiresUpdateCompletionInLog() throws {
        let cases: [(String, SessionState)] = [
            ("Update complete, launching Steam...", .handoffPending),
            ("Updating Steam...", .failed)
        ]
        for (output, expected) in cases {
            let url = receiptURL(), prefix = URL(fileURLWithPath: "/synthetic-prefix")
            let manager = SessionManager(url: url)
            let request = try manager.reserveAuxiliary(title: "Install Steam", providerID: "fixture", prefix: prefix)
            let log = url.deletingLastPathComponent().appendingPathComponent("bootstrap.log")
            try Data(output.utf8).write(to: log)
            let process = Process()
            process.arguments = ["/fixture/Steam/steam.exe"]
            let launcher = url.deletingLastPathComponent().appendingPathComponent("launcher")
            try Data("#!/bin/sh\nexit 42\n".utf8).write(to: launcher)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
            process.executableURL = launcher
            try process.run()
            _ = try manager.registerAuxiliary(launch: ManagedLaunch(process: process, log: log), reservationID: request.id)
            process.waitUntilExit()
            try manager.refresh()
            XCTAssertEqual(manager.sessions.first?.state, expected)
        }
    }

    func testLongValidGameTitleSurvivesReopening() throws {
        let url = receiptURL()
        let profile = try GameProfile(steamID: "1", title: String(repeating: "a", count: 512))
        _ = try SessionManager(url: url).reserve(profile: profile, providerID: "fixture", prefix: URL(fileURLWithPath: "/synthetic-prefix"))
        let reopened = SessionManager(url: url)
        XCTAssertNoThrow(try reopened.refresh())
        XCTAssertEqual(reopened.sessions.first?.title, profile.title)
    }

    func testPrefixAliasesCannotEvadeProviderOwnership() throws {
        let url = receiptURL(), root = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let real = root.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        let manager = SessionManager(url: url)
        _ = try manager.reserve(profile: .cs2, providerID: "first", prefix: real.appendingPathComponent("uncreated"))
        let other = try GameProfile(steamID: "1", title: "Other fixture")
        XCTAssertThrowsError(try manager.reserve(profile: other, providerID: "second", prefix: alias.appendingPathComponent("uncreated")))
    }
}
