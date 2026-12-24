import Darwin
import Foundation

// Shared by the GUI and its askpass helper. Only the GUI has Keychain access.
enum SSHChannel {
    static let variable = "MOVIEDOCK_SSH_SOCKET"
    static func open(_ path: String, listener: Bool) -> Int32 {
        var address = sockaddr_un()
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(length)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { dst in
            bytes.withUnsafeBytes { dst.copyBytes(from: $0) }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let status = withUnsafePointer(to: &address) { addr in
            addr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                listener ? bind(fd, $0, length) : connect(fd, $0, length)
            }
        }
        guard status == 0, !listener || listen(fd, 2) == 0 else {
            Darwin.close(fd)
            return -1
        }
        return fd
    }
}
