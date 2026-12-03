import Darwin
import Foundation

/// The app and state-writing CLI commands share a nonblocking advisory lock on
/// the canonical directory itself. The kernel releases it when the owner exits.
public final class DataRootLock {
    public let root: URL
    private let descriptor: Int32

    public init(root: URL) throws {
        let path = try EngineProvider.canonicalPlannedPath(root)
        let canonicalRoot = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: canonicalRoot, withIntermediateDirectories: true)
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
            throw BridgeError("Could not open the GameBridge data directory: \(path).")
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let alreadyLocked = errno == EWOULDBLOCK
            close(fd)
            if alreadyLocked { throw BridgeError("Another GameBridge instance is using this data directory.") }
            throw BridgeError("Could not lock the GameBridge data directory: \(path).")
        }
        self.root = canonicalRoot
        descriptor = fd
    }

    deinit { close(descriptor) }
}
