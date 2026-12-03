import XCTest
@testable import GameBridgeCore

final class DiagnosticsTests: XCTestCase {
    func testCommonOAuthKeysAreRedacted() {
        for key in ["access_token", "access-token", "refresh_token", "id_token", "client_secret"] {
            XCTAssertFalse(DiagnosticPrivacy.redact("{\"\(key)\":\"fixture-secret\"}").contains("fixture-secret"))
            XCTAssertFalse(DiagnosticPrivacy.redact("\(key)=fixture-secret").contains("fixture-secret"))
        }
    }
    func testQuotedSecretsKeepTheirMatchingDelimiterAndEscapes() {
        for message in [#"{"password":"don't-share-rest"}"#,
                        #"{"access_token":"prefix\"escaped-secret-suffix"}"#,
                        #"password='prefix\'escaped-secret-suffix'"#,
                        #"Authorization: "Bearer don't-share-rest\"escaped-secret-suffix""#] {
            let report = DiagnosticPrivacy.redact(message)
            for secret in ["share-rest", "prefix", "escaped-secret-suffix"] {
                XCTAssertFalse(report.contains(secret), report)
            }
        }
    }
    func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gamebridge-diagnostics-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testActivityBoundedPersistenceAndCorruptHistoryPreserved() throws {
        let url = try temporaryDirectory().appendingPathComponent("activity.json")
        let store = ActivityStore(url: url, limit: 2)
        XCTAssertEqual(try store.load(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        for message in ["first", "second", "third"] {
            try store.append(ActivityEvent(operation: "fixture", message: message))
        }
        XCTAssertEqual(try ActivityStore(url: url).load().map(\.message), ["third", "second"])
        let corrupt = Data("corrupt historical events".utf8)
        try corrupt.write(to: url)
        XCTAssertThrowsError(try store.append(ActivityEvent(operation: "fixture", message: "new")))
        XCTAssertEqual(try Data(contentsOf: url), corrupt)
    }

    func testExportReadsOnlyAppEventsAndRedactsPrivateFields() throws {
        let directory = try temporaryDirectory()
        let store = ActivityStore(url: directory.appendingPathComponent("activity.json"))
        try store.append(ActivityEvent(operation: "fixture", message: "\(NSHomeDirectory()) test@example.com token=private 10.2.3.4"))
        let destination = directory.appendingPathComponent("report.json")
        try store.export(to: destination, context: ["appVersion": "0.3", "account": "must-not-export", "logs": "must-not-export"])
        let report = try String(contentsOf: destination)
        for secret in [NSHomeDirectory(), "test@example.com", "token=private", "10.2.3.4", "must-not-export"] {
            XCTAssertFalse(report.contains(secret))
        }
        XCTAssertTrue(report.contains("0.3"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: destination)) as? [String: Any])
        XCTAssertTrue((object["scope"] as? String)?.contains("no Steam/account/game logs") == true)
    }

    func testActivityNeverFollowsARecordSymlink() throws {
        let directory = try temporaryDirectory()
        let original = directory.appendingPathComponent("outside.json")
        try Data("do not change".utf8).write(to: original)
        let link = directory.appendingPathComponent("activity.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        let store = ActivityStore(url: link)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.append(ActivityEvent(operation: "fixture", message: "new")))
        XCTAssertEqual(try String(contentsOf: original), "do not change")
    }

    func testCommonCredentialFormsAreRedacted() {
        let input = #"Authorization: Bearer header-secret\n{\"token\":\"json-secret\"} password=\"quoted secret\" Bearer bare-secret"#
            .replacingOccurrences(of: #"\n"#, with: "\n")
            .replacingOccurrences(of: #"\""#, with: "\"")
        let output = DiagnosticPrivacy.redact(input)
        for value in ["header-secret", "json-secret", "quoted secret", "bare-secret"] {
            XCTAssertFalse(output.contains(value))
        }
    }

    func testExportCannotReplaceItsSourceOrAHardLinkToIt() throws {
        let directory = try temporaryDirectory()
        let url = directory.appendingPathComponent("activity.json")
        let store = ActivityStore(url: url)
        try store.append(ActivityEvent(operation: "fixture", message: "preserve"))
        let before = try Data(contentsOf: url)
        XCTAssertThrowsError(try store.export(to: url))
        let linked = directory.appendingPathComponent("linked.json")
        try FileManager.default.linkItem(at: url, to: linked)
        XCTAssertThrowsError(try store.export(to: linked))
        XCTAssertEqual(try Data(contentsOf: url), before)
    }
}
