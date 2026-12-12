import Foundation
import Darwin

/// Reads headers and import descriptors only. A DLL import is evidence of a dependency,
/// not proof that a particular rendering path is selected at runtime.
public struct WindowsExecutable: Codable, Equatable, Sendable {
    public enum Architecture: String, Codable, Sendable { case x86, x64, arm64, arm64ec }
    public let name: String
    public let architecture: Architecture
    public let imports: [String]
    public let engine: String?

    public static func inspect(_ url: URL) throws -> Self {
        let image = try PEReader(url).readImage(requireExecutable: true)
        let folder = url.deletingLastPathComponent()
        var imports = Set(image.imports)
        let unity = folder.appendingPathComponent("UnityPlayer.dll")
        if let player = try? PEReader(unity).readImage(requireExecutable: false),
           player.architecture == image.architecture {
            imports.insert("unityplayer.dll")
            imports.formUnion(player.imports)
        }
        let engine: String?
        if imports.contains("unityplayer.dll") { engine = "Unity" }
        else if url.lastPathComponent.lowercased().contains("-win64-shipping.")
            || imports.contains(where: { $0.hasPrefix("unrealengine") }) { engine = "Unreal Engine" }
        else if imports.contains("engine2.dll") { engine = "Source 2" }
        else { engine = nil }
        return Self(name: url.lastPathComponent, architecture: image.architecture,
                    imports: imports.sorted(), engine: engine)
    }

    /// Limit traversal even when the caller selects a library root by mistake.
    /// Never run a discovered file. Steam retains control of the actual entry point.
    static func discover(in folder: URL, preferred: [String]) -> (URL, Self)? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard folder.isFileURL, folder.standardizedFileURL.path != "/" else { return nil }
        // Large games can have thousands of assets before the first .exe in
        // directory enumeration order. Check known root-level names first.
        for name in preferred.prefix(32) where GameRule.validExecutable(name) {
            let candidate = folder.appendingPathComponent(name)
            guard !Task.isCancelled else { return nil }
            if let image = try? inspect(candidate) { return (candidate, image) }
        }
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                  options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { return nil }
        let names = Set(preferred.map { $0.lowercased() })
        var candidates = [(URL, Int)]()
        for _ in 0..<4096 {
            guard !Task.isCancelled, let url = walk.nextObject() as? URL else { break }
            guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true else {
                walk.skipDescendants()
                continue
            }
            let name = url.lastPathComponent.lowercased()
            if values.isDirectory == true {
                if walk.level >= 5 || ["content", "assets", "movies", "textures", "_commonredist",
                    "redist", "support", "prereq", "paks", "localization"].contains(name) || name.hasSuffix("_data") {
                    walk.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true, name.hasSuffix(".exe"),
                  !["unins", "setup", "crash", "redist", "installer", "dxsetup", "updater", "reporter",
                    "easyanticheat", "battleye", "steamservice", "steamwebhelper", "unitycrashhandler"]
                    .contains(where: { name.contains($0) }) else { continue }
            var score = names.contains(name) ? 1000 : 0
            if name.hasSuffix("-win64-shipping.exe") { score += 100 }
            if name.contains("launcher") { score -= 50 }
            candidates.append((url, score - walk.level))
            if candidates.count >= 64 { break }
        }
        candidates.sort { $0.1 == $1.1 ? $0.0.path < $1.0.path : $0.1 > $1.1 }
        var best: (URL, Self, Int)?
        for (url, priority) in candidates.prefix(10) {
            guard !Task.isCancelled else { break }
            guard let image = try? inspect(url) else { continue }
            let score = priority + (image.engine != nil ? 20 : 0)
                + (GameRenderer.detected(in: image.imports).isEmpty ? 0 : 30)
            if score > (best?.2 ?? Int.min) { best = (url, image, score) }
            if priority > 900 { break }
        }
        return best.map { ($0.0, $0.1) }
    }
}

/// File-backed RVA translation. Never map or allocate the executable's virtual image.
private final class PEReader {
    private let file: FileHandle
    private let length: Int
    private var remaining = 512 * 1024
    private let invalid = BridgeError("Invalid or unsupported Windows executable headers.")

    init(_ url: URL) throws {
        guard url.isFileURL else { throw BridgeError("Select a local Windows executable.") }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 64 else {
            if fd >= 0 { close(fd) }
            throw BridgeError("Select a readable Windows executable file.")
        }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        length = Int(info.st_size)
    }

    func bytes(_ offset: Int, _ count: Int) throws -> [UInt8] {
        try Task.checkCancellation()
        guard offset >= 0, count > 0, count <= remaining, offset <= length - count else { throw invalid }
        remaining -= count
        try file.seek(toOffset: UInt64(offset))
        guard let data = try file.read(upToCount: count), data.count == count else { throw invalid }
        return Array(data)
    }

    func readImage(requireExecutable: Bool) throws -> (architecture: WindowsExecutable.Architecture, imports: [String]) {
        func word(_ b: [UInt8], _ p: Int) -> Int { Int(b[p]) | (Int(b[p + 1]) << 8) }
        func dword(_ b: [UInt8], _ p: Int) -> Int { word(b, p) | (word(b, p + 2) << 16) }
        let dos = try bytes(0, 64)
        let pe = dword(dos, 60)
        guard word(dos, 0) == 0x5a4d, pe >= 64 else { throw invalid }
        let coff = try bytes(pe, 24)
        let sectionCount = word(coff, 6), optionalSize = word(coff, 20)
        guard dword(coff, 0) == 0x4550, (1...96).contains(sectionCount), (96...4096).contains(optionalSize),
              word(coff, 22) & 2 != 0, !requireExecutable || word(coff, 22) & 0x2000 == 0 else { throw invalid }
        let header = try bytes(pe + 24, optionalSize)
        let arch: WindowsExecutable.Architecture
        switch (word(coff, 4), word(header, 0)) {
        case (0x14c, 0x10b): arch = .x86
        case (0x8664, 0x20b): arch = .x64
        case (0xaa64, 0x20b): arch = .arm64
        case (0xa641, 0x20b): arch = .arm64ec
        default: throw invalid
        }
        let directories = arch == .x86 ? 96 : 112
        guard optionalSize >= directories else { throw invalid }
        let count = dword(header, directories - 4)
        guard count <= (optionalSize - directories) / 8 else { throw invalid }
        let sections = try bytes(pe + 24 + optionalSize, sectionCount * 40)
        func readRVA(_ rva: Int, size: Int, partial: Bool = false) throws -> [UInt8] {
            for start in stride(from: 0, to: sections.count, by: 40) {
                let delta = rva - dword(sections, start + 12)
                let left = dword(sections, start + 16) - delta
                guard delta >= 0, left > 0 else { continue }
                guard partial || left >= size else { throw invalid }
                return try bytes(dword(sections, start + 20) + delta, min(size, left))
            }
            throw invalid
        }
        var result = Set<String>()
        for (index, stride, field) in [(1, 20, 12), (13, 32, 4)] where index < count {
            let base = dword(header, directories + index * 8)
            let size = dword(header, directories + index * 8 + 4)
            if base == 0 && size == 0 { continue }
            guard base != 0, size >= stride else { throw invalid }
            var ended = false
            for i in 0..<min(size / stride, 512) {
                let entry = try readRVA(base + i * stride, size: stride)
                if entry.allSatisfy({ $0 == 0 }) { ended = true; break }
                var name = dword(entry, field)
                if index == 13 && dword(entry, 0) & 1 == 0 {
                    guard arch == .x86 else { throw invalid }
                    name -= dword(header, 28)
                }
                guard name > 0 else { throw invalid }
                let raw = try readRVA(name, size: 256, partial: true)
                guard let end = raw.firstIndex(of: 0), end > 0,
                      raw[..<end].allSatisfy({ (32...126).contains($0) }) else { throw invalid }
                result.insert(String(decoding: raw[..<end], as: UTF8.self).lowercased())
            }
            guard ended else { throw invalid }
        }
        return (arch, result.sorted())
    }
}
