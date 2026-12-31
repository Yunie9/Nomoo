import Darwin
import Dispatch
import Foundation

/// Owns the local listener. Construct and stop it on the main thread.
final class AutomationServer {
    let socketPath: String
    // Only the listener queue changes this count. Leave excess connections
    // in the bounded socket backlog instead of queueing unbounded work.
    private let listenerQueue = DispatchQueue(label: "dev.nomoo.automation", qos: .userInitiated)
    private static let clientLimit = 8
    private var clients = 0
    private let source: DispatchSourceRead
    private let socketIdentity: stat
    typealias Handler = @MainActor (AutomationRequest, Client) async -> AutomationReply
    private let handler: Handler

    // The connection stays open until the handler returns. Recheck before
    // committing an operation that yielded while saving terminal output.
    struct Client: Sendable {
        fileprivate let descriptor: Int32
        fileprivate let deadline: DispatchTime

        var isCurrent: Bool {
            // Darwin POLLHUP also reports shutdown(SHUT_WR). A zero-byte
            // send checks the reply side without adding bytes to the stream.
            DispatchTime.now() < deadline && Darwin.send(descriptor, nil, 0, 0) == 0
        }
    }

    private var isRunning = true

    init(socketPath requestedPath: String? = nil,
         handler: @escaping Handler) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        let primaryPath = try requestedPath ?? AutomationSocket.defaultPath()
        let directory = (primaryPath as NSString).deletingLastPathComponent
        try Self.preparePrivateDirectory(directory)

        let lock = try Self.acquireLock(primaryPath + ".lock")
        if lock == nil && requestedPath != nil {
            throw AutomationError("Another Nomoo instance owns this automation socket.")
        }
        let instanceID = UUID().uuidString.prefix(8)
        let path = lock == nil ? directory + "/app-\(getpid())-\(instanceID).sock" : primaryPath
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var bound = false
        var started = false
        defer {
            if !started {
                if bound { unlink(path) }
                if fd >= 0 { close(fd) }
                if let lock { close(lock) }
            }
        }

        guard fd >= 0 else { throw AutomationSocket.systemError("Create Nomoo listener") }
        try AutomationSocket.prepare(fd)
        // The primary name is protected by the lock. A crash can leave its socket behind.
        if lock != nil { try Self.removeStaleSocket(path) }
        try AutomationSocket.withAddress(path) { address, length in
            guard bind(fd, address, length) == 0 else {
                throw AutomationSocket.systemError("Bind Nomoo listener")
            }
        }
        bound = true
        guard chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
            throw AutomationSocket.systemError("Start Nomoo listener")
        }
        var info = stat()
        guard lstat(path, &info) == 0 else { throw AutomationSocket.systemError("Inspect Nomoo listener") }

        self.socketPath = path
        self.socketIdentity = info
        self.handler = handler
        self.source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: listenerQueue)
        source.setEventHandler { [weak self] in self?.acceptConnection(listener: fd) }
        source.setCancelHandler {
            close(fd)
            if let lock { close(lock) }
        }
        source.resume()
        started = true
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        isRunning = false
        closeListener()
    }

    deinit { closeListener() }

    private func closeListener() {
        guard !source.isCancelled else { return }
        var info = stat()
        if lstat(socketPath, &info) == 0,
           info.st_dev == socketIdentity.st_dev, info.st_ino == socketIdentity.st_ino {
            unlink(socketPath)
        }
        source.cancel()
    }

    private func acceptConnection(listener: Int32) {
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return }
        do {
            try AutomationSocket.prepare(client)
            try AutomationSocket.verifyPeer(client)
        } catch {
            close(client)
            return
        }
        clients += 1
        if clients == Self.clientLimit { source.suspend() }
        let accepted = DispatchTime.now()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            handleConnection(client, accepted: accepted)
        }
    }

    private func handleConnection(_ client: Int32, accepted: DispatchTime) {
        do {
            let request = try AutomationSocket.receive(AutomationRequest.self, from: client,
                                                        limit: AutomationSocket.requestLimit,
                                                        deadline: accepted + .seconds(2))
            try request.validate()
            let caller = Client(descriptor: client, deadline: accepted + AutomationSocket.requestTimeout)
            Task { @MainActor [self] in
                var reply: AutomationReply
                if !caller.isCurrent {
                    reply = AutomationReply(success: false, message: AutomationSocket.Timeout().localizedDescription)
                    reply.code = "TIMEOUT"
                } else if !isRunning {
                    reply = AutomationReply(success: false, message: "Nomoo is quitting.")
                    reply.code = "BUSY"
                } else {
                    reply = await handler(request, caller)
                }
                finish(client, reply: reply)
            }
        } catch {
            var failure = AutomationReply(success: false, message: error.localizedDescription)
            failure.code = error is AutomationSocket.Timeout ? "TIMEOUT" : "INVALID_ARGUMENT"
            finish(client, reply: failure)
        }
    }

    private func finish(_ client: Int32, reply: AutomationReply) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            sendReply(reply, to: client)
            close(client)
            listenerQueue.async { [self] in
                if clients == Self.clientLimit { source.resume() }
                clients -= 1
            }
        }
    }

    private func sendReply(_ reply: AutomationReply, to client: Int32) {
        do { try AutomationSocket.send(reply, to: client, limit: AutomationSocket.replyLimit) }
        catch is AutomationError {
            // Check the envelope size before retrying. Never append a second message to a failed write.
            guard let data = try? JSONEncoder().encode(reply), data.count > AutomationSocket.replyLimit else { return }
            var failure = AutomationReply(success:false, message:"Response too large. Narrow the requested range.")
            failure.code = "TOO_LARGE"
            try? AutomationSocket.send(failure, to:client, limit:AutomationSocket.replyLimit)
        } catch { return }
    }

    private static func preparePrivateDirectory(_ path: String) throws {
        if mkdir(path, 0o700) == -1 && errno != EEXIST {
            throw AutomationSocket.systemError("Create Nomoo socket directory")
        }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else {
            throw AutomationError("The Nomoo socket directory must be owned by the current user and have mode 0700.")
        }
    }

    private static func acquireLock(_ path: String) throws -> Int32? {
        let fd = open(path, O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_RDWR, mode_t(0o600))
        guard fd >= 0 else { throw AutomationSocket.systemError("Open Nomoo socket lock") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o777 == 0o600 else {
            close(fd)
            throw AutomationError("The Nomoo socket lock must be a private file owned by the current user.")
        }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
        let lockError = errno
        close(fd)
        if lockError == EWOULDBLOCK { return nil }
        throw AutomationSocket.systemError("Lock Nomoo socket", code: lockError)
    }

    private static func removeStaleSocket(_ path: String) throws {
        var info = stat()
        if lstat(path, &info) != 0 {
            guard errno == ENOENT else { throw AutomationSocket.systemError("Inspect stale Nomoo socket") }
            return
        }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else {
            throw AutomationError("The Nomoo socket pathname is already used by another file.")
        }
        guard unlink(path) == 0 else { throw AutomationSocket.systemError("Remove stale Nomoo socket") }
    }
}
