import Darwin
import Dispatch
import Foundation

public enum AutomationSocket {
    public struct Timeout: LocalizedError {
        public var errorDescription: String? { "Nomoo automation timed out." }
    }

    static let requestTimeout: DispatchTimeInterval = .seconds(8)

    public static func request(_ request: AutomationRequest, socketPath: String? = nil,
                               deadline: DispatchTime = .distantFuture) throws -> AutomationReply {
        let end = min(deadline, .now() + requestTimeout)
        guard DispatchTime.now() < end else { throw Timeout() }
        try request.validate()
        let path = try socketPath ?? clientPath()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw systemError("Create socket") }
        defer { close(fd) }
        try prepare(fd)
        try withAddress(path) { address, length in
            if connect(fd, address, length) != 0 {
                guard errno == EINPROGRESS else { throw systemError("Connect to Nomoo") }
                try wait(fd, events: POLLOUT, until: min(end, .now() + .seconds(2)))
                var result: Int32 = 0
                var size = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &result, &size) == 0 else {
                    throw systemError("Connect to Nomoo")
                }
                if result != 0 { throw systemError("Connect to Nomoo", code: result) }
            }
        }
        try verifyPeer(fd)
        try send(request, to: fd, limit: requestLimit, deadline: min(end, .now() + .seconds(2)))
        return try receive(AutomationReply.self, from: fd, limit: replyLimit, deadline: end)
    }

    public static let requestLimit = 16 * 1024
    public static let replyLimit = 256 * 1024

    // The app always binds its own listener. Only the CLI may inherit a target.
    // A shell can resolve a different build's helper via a user-managed PATH.
    static func clientPath(profile: NomooProfile = .current,
                           environment: [String: String] = ProcessInfo.processInfo.environment) throws -> String {
        let inherited = environment["NOMOO_SOCKET_PATH"]
        let other: NomooProfile = profile == .release ? .development : .release
        let otherDirectory = (try defaultPath(for: other) as NSString).deletingLastPathComponent
        // Older terminals have no profile variable. Check the directory as well
        // so secondary instances (app-PID-ID.sock) are covered.
        if (inherited as NSString?)?.deletingLastPathComponent == otherDirectory ||
            (environment["NOMOO_PROFILE"] == other.rawValue && environment["NOMOO_INSTANCE_ID"] != nil) {
            throw AutomationError("This CLI targets \(profile.name), but the terminal belongs to \(other.name). Use \"$NOMOO_CLI_PATH\" in that terminal or run this helper from an external shell.")
        }
        return try inherited ?? defaultPath(for: profile)
    }

    static func defaultPath(for profile: NomooProfile = .current) throws -> String {
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard length > 1 else { throw systemError("Locate the user temporary directory") }
        var bytes = [CChar](repeating: 0, count: length)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &bytes, bytes.count) == length else {
            throw systemError("Locate the user temporary directory")
        }
        return bytes.withUnsafeBufferPointer {
            String(cString: $0.baseAddress!) + profile.directoryName + "/app.sock"
        }
    }

    static func withAddress<T>(_ path: String, _ operation: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var address = sockaddr_un()
        let bytes = path.utf8CString
        guard path.hasPrefix("/"), !path.utf8.contains(0), bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw AutomationError("The Nomoo socket path is invalid or too long.")
        }
        // Darwin's SUN_LEN excludes the trailing NUL.
        let length = MemoryLayout.offset(of: \sockaddr_un.sun_path)! + bytes.count - 1
        address.sun_len = UInt8(length)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
        }
        return try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try operation($0, socklen_t(length))
            }
        }
    }

    static func prepare(_ fd: Int32) throws {
        var enabled: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) >= 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) >= 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0
        else { throw systemError("Configure socket") }
    }

    static func verifyPeer(_ fd: Int32) throws {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else {
            throw AutomationError("Nomoo automation requires a peer owned by the current user.")
        }
    }

    static func receive<T: Decodable>(_ type: T.Type, from fd: Int32, limit: Int,
                                      deadline: DispatchTime = .now() + .seconds(2)) throws -> T {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            try wait(fd, events: POLLIN, until: deadline)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { continue }
            guard count >= 0 else { throw systemError("Read from Nomoo socket") }
            guard count > 0 else { throw AutomationError("Nomoo socket closed before a complete message arrived.") }
            let chunk = buffer.prefix(count)
            let end = chunk.firstIndex(of: 10)
            let body = chunk[..<(end ?? chunk.endIndex)]
            guard data.count + body.count <= limit else {
                throw AutomationError("The Nomoo automation message exceeds the size limit.")
            }
            data.append(contentsOf: body)
            if end != nil { return try JSONDecoder().decode(type, from: data) }
        }
    }

    static func send<T: Encodable>(_ value: T, to fd: Int32, limit: Int,
                                   deadline: DispatchTime = .now() + .seconds(2)) throws {
        var data = try JSONEncoder().encode(value)
        guard data.count <= limit else { throw AutomationError("The Nomoo automation message exceeds the size limit.") }
        data.append(10)
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try wait(fd, events: POLLOUT, until: deadline)
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { continue }
                guard count > 0 else { throw systemError("Write to Nomoo socket") }
                offset += count
            }
        }
    }

    private static func wait(_ fd: Int32, events: Int32, until deadline: DispatchTime) throws {
        var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw Timeout() }
            let remaining = deadline.uptimeNanoseconds - now
            let milliseconds = Int32(clamping: (remaining + 999_999) / 1_000_000)
            let result = poll(&descriptor, 1, milliseconds)
            if result < 0 && errno == EINTR { continue }
            guard result >= 0 else { throw systemError("Wait on Nomoo socket") }
            guard result > 0, DispatchTime.now() < deadline else { throw Timeout() }
            return
        }
    }

    static func systemError(_ operation: String, code: Int32 = errno) -> AutomationError {
        AutomationError("\(operation): \(String(cString: strerror(code))).")
    }
}
