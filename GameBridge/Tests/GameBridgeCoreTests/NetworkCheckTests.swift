import XCTest
import Darwin
@testable import GameBridgeCore

final class NetworkCheckTests: XCTestCase {
    func report(_ trips: [Double?], kind: String = "Wi-Fi", blocked: Bool = false, mtu: Int = 1500) -> NetworkReport {
        NetworkReport(interface: "en0", kind: kind, mtu: mtu, largePacketsBlocked: blocked, roundTrips: trips)
    }

    func testSteadyConnectionIsGood() {
        let r = report(Array(repeating: 2.1, count: 50), kind: "Ethernet")
        XCTAssertEqual(r.level, .good)
        XCTAssertTrue(r.summary.hasPrefix("Connection looks good"))
    }

    // A Tailscale exit node (MTU 1280) made CS2 report "Failed to reach any official servers".
    func testTunnelThatDropsGamePacketsBlocksOnlinePlay() {
        let r = report(Array(repeating: 7.0, count: 50), kind: "VPN or tunnel", blocked: true, mtu: 1280)
        XCTAssertEqual(r.level, .blocking)
        XCTAssertTrue(r.summary.contains("1280 bytes"))
        XCTAssertTrue(r.summary.contains("exit node"))
    }

    // The user's Wi-Fi: about 6 ms, with ~22% of packets ramping up to ~150 ms.
    func testRecurringWiFiSpikesWarn() {
        var trips: [Double?] = Array(repeating: 6.3, count: 39)
        trips += [41, 63, 87, 111, 134, 150, 157, 95, 70, 48, 120]
        let r = report(trips)
        XCTAssertEqual(r.level, .warning)
        XCTAssertGreaterThan(r.spikePercent, 15)
        XCTAssertTrue(r.summary.contains("up to 157 ms"))
        XCTAssertTrue(r.summary.contains("Comparing with Ethernet"))
    }

    func testOneSlowReplyIsNotASpikeProblem() {
        var trips: [Double?] = Array(repeating: 6.0, count: 49)
        trips.append(80)
        XCTAssertEqual(report(trips).level, .good)
    }

    func testHeavyLossAndUnavailableProbeAreDistinct() {
        XCTAssertEqual(report(Array(repeating: nil, count: 15) + Array(repeating: 5.0, count: 35)).level, .blocking)
        let none = report([])
        XCTAssertEqual(none.level, .unknown)
        XCTAssertTrue(none.summary.hasPrefix("Connection check unavailable"))
        XCTAssertEqual(report(Array(repeating: nil, count: 50)).level, .unknown)
        XCTAssertFalse(none.summary.contains("Online games will not connect"))
    }

    func testLossWithoutSpikesIsReportedAsLoss() {
        let r = report([nil] + Array(repeating: 5.0, count: 49))
        XCTAssertEqual(r.level, .warning)
        XCTAssertFalse(r.summary.contains("lag spikes"))
        XCTAssertTrue(r.summary.contains("2% of probes"))
    }

    func testUnansweredProbesRespectTheOverallDeadline() throws {
        let sink = socket(AF_INET, SOCK_DGRAM, 0)
        guard sink >= 0 else { throw XCTSkip("Loopback socket unavailable") }
        defer { close(sink) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(sink, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { throw XCTSkip("Loopback bind unavailable: \(errno)") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sink, $0, &length) }
        }
        XCTAssertEqual(named, 0)
        let start = Date()
        let trips = NetworkCheck.probe(address, count: 50, interval: 0.1, until: .now() + 0.15)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.6)
        XCTAssertEqual(trips.count, 1)
        XCTAssertNil(trips[0])
    }

    func testSlowDNSDoesNotHoldTheCallerPastItsDeadline() {
        let finished = expectation(description: "DNS worker finishes after caller returns")
        let start = Date()
        let address = NetworkCheck.resolve(until: .now() + 0.02) {
            Thread.sleep(forTimeInterval: 0.2)
            finished.fulfill()
            return sockaddr_in()
        }
        XCTAssertNil(address)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.15)
        wait(for: [finished], timeout: 1)
    }

    func testStunRequestCarriesPaddingAndMagicCookie() {
        let plain = NetworkCheck.stunRequest(padding: 0)
        XCTAssertEqual(plain.count, 20)
        XCTAssertEqual(Array(plain[4..<8]), [0x21, 0x12, 0xA4, 0x42])
        let padded = NetworkCheck.stunRequest(padding: 1248)
        XCTAssertEqual(padded.count + 28, 1300)  // what largePacketRejected sends, including IP and UDP headers
    }

    func testStunResponseRejectsWrongTypeCookieTransactionAndTruncation() {
        let request = NetworkCheck.stunRequest(padding: 0)
        var response = request
        response[0] = 0x01
        XCTAssertTrue(NetworkCheck.validStunResponse(response, request: request))
        for index in [0, 1, 4, 8] {
            var invalid = response; invalid[index] ^= 0x01
            XCTAssertFalse(NetworkCheck.validStunResponse(invalid, request: request))
        }
        var truncated = response; truncated[3] = 4
        XCTAssertFalse(NetworkCheck.validStunResponse(truncated, request: request))
        var unaligned = response; unaligned[3] = 1; unaligned.append(0)
        XCTAssertFalse(NetworkCheck.validStunResponse(unaligned, request: request))
        XCTAssertFalse(NetworkCheck.validStunResponse(Array(response.prefix(19)), request: request))
    }

    func testPercentilesClampInvalidInputsAndUseNearestRank() {
        let r = report([1, 2, 3, 4])
        XCTAssertEqual(r.percentile(50), 2)
        XCTAssertEqual(r.percentile(95), 4)
        XCTAssertEqual(r.percentile(-10), 1)
        XCTAssertEqual(r.percentile(200), 4)
        XCTAssertEqual(r.percentile(.nan), 2)
    }

    func testStunAttributePaddingAndTruncatedAttributeAreValidated() {
        let padded = NetworkCheck.stunRequest(padding: 1)
        XCTAssertEqual(padded.count, 28)
        XCTAssertEqual(Array(padded[22..<24]), [0, 1])
        var response = padded; response[0] = 1
        XCTAssertTrue(NetworkCheck.validStunResponse(response, request: padded))
        response[23] = 5
        XCTAssertFalse(NetworkCheck.validStunResponse(response, request: padded))
    }
}
