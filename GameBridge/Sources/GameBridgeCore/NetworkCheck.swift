import Foundation
import Darwin

/// Advisory measurements to one UDP test server. These do not establish whether
/// a particular game's servers are reachable or locate the cause of latency.
public struct NetworkReport: Equatable {
    public enum Level: Int, Comparable {
        case unknown = -1, good = 0, warning, blocking
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }
    public let interface: String
    public let kind: String           // "Wi-Fi", "Ethernet", "VPN or tunnel" or "network"
    public let mtu: Int
    public let largePacketsBlocked: Bool
    public let roundTrips: [Double?]  // milliseconds; nil means no reply

    public var replies: [Double] { roundTrips.compactMap { $0 } }
    public var lossPercent: Double {
        roundTrips.isEmpty ? 100 : 100 * Double(roundTrips.count - replies.count) / Double(roundTrips.count)
    }
    public var median: Double? { percentile(50) }
    public var worst: Double? { replies.max() }
    /// Share of replies at least 30 ms slower than the median.
    public var spikePercent: Double {
        guard let median, !replies.isEmpty else { return 0 }
        return 100 * Double(replies.filter { $0 > median + 30 }.count) / Double(replies.count)
    }
    public func percentile(_ p: Double) -> Double? {
        let sorted = replies.sorted()
        guard !sorted.isEmpty else { return nil }
        let percentage = p.isFinite ? max(0, min(100, p)) : 50
        let index = max(0, Int(ceil(Double(sorted.count) * percentage / 100)) - 1)
        return sorted[min(sorted.count - 1, index)]
    }

    public var level: Level {
        if largePacketsBlocked { return .blocking }
        if replies.isEmpty { return .unknown }
        if lossPercent >= 20 { return .blocking }
        if spikePercent >= 3 || lossPercent >= 2 { return .warning }
        return .good
    }

    /// One plain-language sentence for players.
    public var summary: String {
        let ms = { (v: Double?) in v.map { String(format: "%.0f ms", $0) } ?? "no reply" }
        if largePacketsBlocked {
            let limit = mtu > 0 ? " (MTU \(mtu) bytes)" : ""
            return "Your \(kind) route\(limit) rejected a 1,300-byte test packet. Online play may be affected. "
                + "If you use a VPN or a Tailscale exit node, try playing without it."
        }
        if replies.isEmpty { return "Connection check unavailable: the UDP test server did not reply. This does not establish whether your game can connect." }
        if lossPercent >= 20 {
            return String(format: "The UDP test server did not reply to %.0f%% of probes. Online play may be affected.", lossPercent)
        }
        if level == .warning {
            if spikePercent < 3 {
                return String(format: "The UDP test server did not reply to %.0f%% of probes. Online play may be affected.", lossPercent)
            }
            let fix = kind == "Wi-Fi" ? " Comparing with Ethernet may help identify the cause." : ""
            return String(format: "Probes to the UDP test server over %@ have lag spikes: usually %@, but up to %@ on %.0f%% of replies. Online games may feel jittery.%@",
                          kind, ms(median), ms(worst), spikePercent, fix)
        }
        return "Connection looks good to the UDP test server: \(ms(median)), steady, over \(kind)."
    }
}

public enum NetworkCheck {
    /// Public STUN server on an anycast network, so the reply comes from somewhere nearby.
    public static let server = (host: "stun.cloudflare.com", port: "3478")

    /// Runs only when explicitly requested. DNS, interface queries and probing
    /// share a time budget. It never gates launching.
    public static func run(count: Int = 50, interval: TimeInterval = 0.1, timeout: TimeInterval = 6) -> NetworkReport {
        let deadline = DispatchTime.now() + max(0, timeout)
        let address = resolve(until: deadline)
        let (interface, mtu) = defaultInterface(destination: address, until: deadline)
        guard let address, !Task.isCancelled, DispatchTime.now() < deadline else {
            return NetworkReport(interface: interface, kind: kind(of: interface, until: deadline), mtu: mtu, largePacketsBlocked: false, roundTrips: [])
        }
        let blocked = largePacketRejected(address)
        let roundTrips = probe(address, count: count, interval: interval, until: deadline)
        return NetworkReport(interface: interface, kind: kind(of: interface, until: deadline), mtu: mtu, largePacketsBlocked: blocked, roundTrips: roundTrips)
    }

    static func probe(_ address: sockaddr_in, count: Int, interval: TimeInterval, until deadline: DispatchTime) -> [Double?] {
        var roundTrips: [Double?] = []
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        if fd >= 0 {
            defer { close(fd) }
            for _ in 0..<max(0, count) {
                guard !Task.isCancelled, DispatchTime.now() < deadline else { break }
                let start = DispatchTime.now().uptimeNanoseconds
                roundTrips.append(stunRoundTrip(fd, address, padding: 0, until: min(deadline, .now() + 1))
                    ? Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 : nil)
                let remaining = Double(deadline.uptimeNanoseconds - min(deadline.uptimeNanoseconds, DispatchTime.now().uptimeNanoseconds)) / 1e9
                Thread.sleep(forTimeInterval: min(max(0, interval), remaining))
            }
        }
        return roundTrips
    }

    static func budget(until deadline: DispatchTime) -> TimeInterval {
        Double(deadline.uptimeNanoseconds - min(deadline.uptimeNanoseconds, DispatchTime.now().uptimeNanoseconds)) / 1e9
    }

    static func kind(of interface: String, until deadline: DispatchTime = .now() + 1) -> String {
        if interface.hasPrefix("utun") || interface.hasPrefix("ipsec") || interface.hasPrefix("ppp") { return "VPN or tunnel" }
        if interface.hasPrefix("en") {
            guard !Task.isCancelled, budget(until: deadline) > 0 else { return "network" }
            let ports = (try? ProcessRunner.capture("/usr/sbin/networksetup", ["-listallhardwareports"], timeout: min(1, budget(until: deadline)))) ?? ""
            let blocks = ports.components(separatedBy: "\n\n")
            if let block = blocks.first(where: { $0.contains("Device: \(interface)\n") || $0.hasSuffix("Device: \(interface)") }) {
                return block.contains("Wi-Fi") ? "Wi-Fi" : "Ethernet"
            }
        }
        return "network"
    }

    /// The route to the test server, including split-tunnel VPN routes.
    static func defaultInterface(destination: sockaddr_in? = nil, until deadline: DispatchTime = .now() + 1) -> (String, Int) {
        var target = "default"
        if var address = destination?.sin_addr {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            if inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil { target = String(cString: buffer) }
        }
        guard !Task.isCancelled, budget(until: deadline) > 0 else { return ("unknown", 0) }
        let route = (try? ProcessRunner.capture("/sbin/route", ["-n", "get", target], timeout: min(1, budget(until: deadline)))) ?? ""
        let name = route.split(separator: "\n").first { $0.contains("interface:") }
            .flatMap { row -> String? in
                let fields = row.split(separator: ":", maxSplits: 1)
                return fields.count == 2 ? String(fields[1]).trimmingCharacters(in: .whitespaces) : nil
            } ?? "unknown"
        var mtu = 0
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0 {
            var cursor = list
            while let entry = cursor {
                if String(cString: entry.pointee.ifa_name) == name, let data = entry.pointee.ifa_data,
                   entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK) {
                    mtu = Int(data.assumingMemoryBound(to: if_data.self).pointee.ifi_mtu)
                }
                cursor = entry.pointee.ifa_next
            }
            freeifaddrs(list)
        }
        return (name, mtu)
    }

    static func resolve() -> sockaddr_in? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(server.host, server.port, &hints, &result) == 0, let info = result else { return nil }
        defer { freeaddrinfo(result) }
        return info.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
    }

    // A system DNS lookup cannot be cancelled. Keep its result alive on its worker
    // while returning within the caller's budget, even when DNS is unresponsive.
    private final class Resolution: @unchecked Sendable {
        let lock = NSLock()
        var address: sockaddr_in?
    }
    static func resolve(until deadline: DispatchTime, lookup: @escaping @Sendable () -> sockaddr_in? = { resolve() }) -> sockaddr_in? {
        let result = Resolution()
        let finished = DispatchGroup()
        finished.enter()
        DispatchQueue.global(qos: .utility).async {
            let address = lookup()
            result.lock.lock()
            result.address = address
            result.lock.unlock()
            finished.leave()
        }
        guard finished.wait(timeout: deadline) == .success else { return nil }
        result.lock.lock()
        defer { result.lock.unlock() }
        return result.address
    }

    /// True when the selected test route refuses this 1,300-byte UDP datagram
    /// with "don't fragment" set. Game servers and packet sizes can differ.
    static func largePacketRejected(_ address: sockaddr_in) -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var on: Int32 = 1
        guard setsockopt(fd, IPPROTO_IP, IP_DONTFRAG, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return false }
        let message = stunRequest(padding: 1300 - 28 - 20 - 4)  // IP + UDP + STUN headers + attribute header
        var target = address
        let sent = message.withUnsafeBytes { bytes in
            withUnsafePointer(to: &target) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent < 0 && errno == EMSGSIZE
    }

    static func stunRequest(padding: Int) -> [UInt8] {
        let padding = max(0, min(padding, 1400))
        var transaction = [UInt8](repeating: 0, count: 12)
        arc4random_buf(&transaction, transaction.count)
        let attributes = padding > 0 ? [0x00, 0x26, UInt8(padding >> 8), UInt8(padding & 0xff)]
            + [UInt8](repeating: 0, count: (padding + 3) / 4 * 4) : []
        let length = attributes.count
        return [0x00, 0x01, UInt8(length >> 8), UInt8(length & 0xff), 0x21, 0x12, 0xA4, 0x42] + transaction + attributes
    }

    static func validStunResponse(_ response: [UInt8], request: [UInt8]) -> Bool {
        guard response.count >= 20, request.count >= 20,
              response[0] == 0x01, response[1] == 0x01,
              Array(response[4..<8]) == [0x21, 0x12, 0xA4, 0x42],
              Array(response[8..<20]) == Array(request[8..<20]) else { return false }
        let declared = Int(response[2]) * 256 + Int(response[3])
        guard declared % 4 == 0 && response.count == 20 + declared else { return false }
        var offset = 20
        while offset < response.count {
            guard offset + 4 <= response.count else { return false }
            let length = Int(response[offset + 2]) * 256 + Int(response[offset + 3])
            let paddedLength = (length + 3) / 4 * 4
            guard offset + 4 + paddedLength <= response.count else { return false }
            offset += 4 + paddedLength
        }
        return offset == response.count
    }

    static func stunRoundTrip(_ fd: Int32, _ address: sockaddr_in, padding: Int, until deadline: DispatchTime = .now() + 1) -> Bool {
        let message = stunRequest(padding: padding)
        var target = address
        let sent = message.withUnsafeBytes { bytes in
            withUnsafePointer(to: &target) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == message.count else { return false }
        var buffer = [UInt8](repeating: 0, count: 1500)
        while !Task.isCancelled, DispatchTime.now() < deadline {
            let remaining = Double(deadline.uptimeNanoseconds - min(deadline.uptimeNanoseconds, DispatchTime.now().uptimeNanoseconds)) / 1e6
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&event, 1, Int32(min(100, ceil(remaining))))
            if ready < 0 { if errno == EINTR { continue }; return false }
            if ready == 0 { continue }
            var source = sockaddr_in()
            var sourceLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = withUnsafeMutablePointer(to: &source) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buffer, buffer.count, MSG_DONTWAIT, $0, &sourceLength)
                }
            }
            if received < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            if received < 0 { return false }
            guard source.sin_family == address.sin_family,
                  source.sin_port == address.sin_port, source.sin_addr.s_addr == address.sin_addr.s_addr else { continue }
            if validStunResponse(Array(buffer.prefix(received)), request: message) { return true }
        }
        return false
    }
}
