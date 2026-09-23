import XCTest
@testable import GameBridgeCore

final class RuntimeTests: XCTestCase {
    func temporaryPaths() throws -> BridgePaths {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GameBridge tests ' $() \(UUID().uuidString)")
        let paths = BridgePaths(root: root)
        try paths.prepareDirectories()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return paths
    }
    func testRequiresPreparedSteam() throws {
        let paths = try temporaryPaths()
        XCTAssertThrowsError(try CommandPlan.steam(paths, action: .playCS2))
        XCTAssertThrowsError(try CommandPlan.game(paths, profile: .cs2))
        XCTAssertThrowsError(try CommandPlan.game(paths, profile: .cs2, install: true))
    }
    private func markSteamPrepared(_ paths: BridgePaths) throws {
        try FileManager.default.createDirectory(at: paths.steam.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: paths.steam)
        try Data().write(to: paths.prefix.appendingPathComponent(".gamebridge-ready"))
    }
    func testSelectedGameUsesSteamIDAsLiteralArgument() throws {
        let paths = try temporaryPaths()
        try markSteamPrepared(paths)
        let profile = try GameProfile(steamID: "570", title: "Name $(literal)", installDirectory: "/Games/-insecure; literal")
        let play = try CommandPlan.game(paths, profile: profile)
        XCTAssertEqual(play.arguments, [paths.steam.path, "-applaunch", "570"])
        let install = try CommandPlan.game(paths, profile: profile, install: true)
        XCTAssertEqual(install.arguments, [paths.steam.path, "steam://install/570"])
        XCTAssertEqual(try CommandPlan.game(paths, profile: .cs2).arguments,
                       [paths.steam.path, "-applaunch", "730", "+fps_max", "120"])
        XCTAssertEqual(try CommandPlan.game(paths, profile: .cs2, install: true).arguments,
                       [paths.steam.path, "steam://install/730"])
    }
    func testRuntimeAndCacheSelectionUseLiteralPathsWithoutDisplayOverrides() throws {
        let original = try temporaryPaths()
        let override = original.root.appendingPathComponent("Selected runtime ' $(literal)/bin/wine")
        let cache = original.root.appendingPathComponent("Shader cache ' $(literal)")
        let paths = BridgePaths(root: original.root, wineOverride: override, shaderCache: cache)
        let plan = CommandPlan.wine(paths, arguments: ["--version"])
        XCTAssertEqual(plan.executable, override)
        XCTAssertEqual(plan.arguments, ["--version"])
        XCTAssertEqual(plan.environment["WINEPREFIX"], original.prefix.path)
        XCTAssertEqual(plan.environment["PATH"], override.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin")
        XCTAssertEqual(plan.environment["DXMT_SHADER_CACHE_PATH"], cache.path)
        XCTAssertEqual(plan.environment["DXMT_LOG_LEVEL"], "error")
        XCTAssertNil(plan.environment["DYLD_INSERT_LIBRARIES"])
        let defaultPlan = CommandPlan.wine(original, arguments: [])
        XCTAssertEqual(defaultPlan.executable, original.runtime.appendingPathComponent("\(RuntimeSpec.bundleName)/Contents/Resources/wine/bin/wine"))
        XCTAssertNil(defaultPlan.environment["DXMT_SHADER_CACHE_PATH"])
        XCTAssertNil(defaultPlan.environment["DXMT_LOG_LEVEL"])
        let changedKeys = Set(plan.environment.keys).filter { plan.environment[$0] != defaultPlan.environment[$0] }
        XCTAssertEqual(Set(changedKeys), ["PATH", "DXMT_SHADER_CACHE_PATH", "DXMT_LOG_LEVEL"])
    }
    func testSteamLaunchKeepsPathsAsSingleArgumentsAndPreservesAuthentication() throws {
        let paths = try temporaryPaths()
        try FileManager.default.createDirectory(at: paths.steam.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: paths.steam)
        try Data().write(to: paths.prefix.appendingPathComponent(".gamebridge-ready"))
        let plan = try CommandPlan.steam(paths, action: .playCS2)
        XCTAssertEqual(plan.arguments, [paths.steam.path, "-applaunch", "730"])
        XCTAssertEqual(plan.environment["WINEPREFIX"], paths.prefix.path)
        XCTAssertNil(plan.environment["DYLD_INSERT_LIBRARIES"])
        XCTAssertFalse(plan.arguments.contains("-insecure"))
        XCTAssertFalse(plan.arguments.contains("-nosteam"))
    }
    func testHashChecksContents() throws {
        let paths = try temporaryPaths()
        let file = paths.downloads.appendingPathComponent("sample")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try Download.sha256(file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
    func testProcessFailureSurfacesExitAndLog() async throws {
        let paths = try temporaryPaths()
        do {
            _ = try await ProcessRunner.run(CommandPlan(executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [], environment: [:]), log: paths.logs.appendingPathComponent("failed.log"))
            XCTFail("Expected failure")
        } catch { XCTAssertTrue(error.localizedDescription.contains("code 1")) }
    }
    func testProcessUsesLiteralArguments() async throws {
        let paths = try temporaryPaths()
        let argument = "path with spaces ' $(do-not-execute)"
        let result = try await ProcessRunner.run(CommandPlan(executable: URL(fileURLWithPath: "/bin/echo"), arguments: [argument], environment: [:]), log: paths.logs.appendingPathComponent("echo.log"))
        XCTAssertEqual(result, argument)
    }
    func testCancellationReapsTheExactChildProcess() async throws {
        let paths = try temporaryPaths()
        let log = paths.logs.appendingPathComponent("cancel.log")
        // Fixed fixture script: report its PID, then replace itself with sleep.
        let command = CommandPlan(executable: URL(fileURLWithPath: "/bin/sh"),
                                  arguments: ["-c", "echo $$; exec /bin/sleep 20"], environment: [:])
        let task = Task { try await ProcessRunner.run(command, log: log) }
        var pid: Int32?
        for _ in 0..<100 where pid == nil {
            pid = Int32((try? String(contentsOf: log))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancellation must throw") }
        catch is CancellationError { }
        catch { XCTFail("Unexpected cancellation error: \(error)") }
        let child = try XCTUnwrap(pid)
        XCTAssertEqual(kill(child, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }
    func testLateLaunchFailureIsAvailableToTheInterface() async throws {
        let paths = try temporaryPaths()
        let log = paths.logs.appendingPathComponent("launch.log")
        let process = try ProcessRunner.start(CommandPlan(executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [], environment: [:]), log: log)
        let launch = ManagedLaunch(process: process, log: log)
        for _ in 0..<100 where process.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(try XCTUnwrap(launch.failure).contains("code 1"))
        XCTAssertTrue(try XCTUnwrap(launch.failure).contains("launch.log"))
    }
}
