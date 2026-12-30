import Foundation
import Darwin

/// Invoked only by an explicit edit action. Never invoke a shell or write the source file.
enum FileFormatter {
    enum Failure: String, Error { case missing, failed, timeout, invalid, tooLarge }

    static func run(_ command: [String], file: URL, input: String, timeout: Double = 10) throws -> String {
        guard let name = command.first, !name.isEmpty else { throw Failure.missing }
        guard input.utf8.count <= FileDocument.sizeLimit else { throw Failure.tooLarge }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy:":")
            + ["/opt/homebrew/bin","/usr/local/bin","/usr/bin","/bin",home+"/.local/bin",home+"/.cargo/bin"]
        let bins = paths.filter { $0.hasPrefix("/") }
        let candidates = name.hasPrefix("/") ? [name] : bins.map { $0 + "/" + name }
        guard let path = candidates.first(where:FileManager.default.isExecutableFile(atPath:)) else { throw Failure.missing }
        let task = Process()
        task.executableURL = URL(fileURLWithPath:path)
        task.arguments = Array(command.dropFirst())
        task.currentDirectoryURL = file.deletingLastPathComponent()
        task.environment = ProcessInfo.processInfo.environment.merging(["PATH":bins.joined(separator:":")]) { _,new in new }
        let stdin = Pipe(), stdout = Pipe()
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = FileHandle.nullDevice
        let writer = stdin.fileHandleForWriting, reader = stdout.fileHandleForReading
        let w = writer.fileDescriptor, r = reader.fileDescriptor
        guard fcntl(w,F_SETNOSIGPIPE,1) == 0, fcntl(w,F_SETFL,O_NONBLOCK) == 0,
              fcntl(r,F_SETFL,O_NONBLOCK) == 0 else { throw Failure.failed }
        try Task.checkCancellation()
        try task.run()
        defer {
            if task.isRunning { kill(task.processIdentifier,SIGKILL) }
            try? writer.close()
            try? reader.close()
        }
        // Drain stdout while writing stdin, including tools producing more than one pipe buffer.
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let bytes = Data(input.utf8)
        var result = Data(), sent = 0
        var fds = [pollfd(fd:r,events:Int16(POLLIN),revents:0),pollfd(fd:w,events:Int16(POLLOUT),revents:0)]
        var block = [UInt8](repeating:0,count:16384)
        while fds[0].fd >= 0 || task.isRunning {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.timeout }
            if fds[1].fd >= 0 && sent == bytes.count {
                try writer.close()
                fds[1].fd = -1
            }
            let ready = poll(&fds,2,50)
            if ready < 0 && errno == EINTR { continue }
            guard ready >= 0 else { throw Failure.failed }
            if fds[0].revents != 0 {
                let n = read(r,&block,block.count)
                if n == 0 { fds[0].fd = -1 }
                else if n > 0 {
                    guard result.count + n <= FileDocument.sizeLimit else { throw Failure.tooLarge }
                    result.append(contentsOf:block.prefix(n))
                } else if errno != EAGAIN && errno != EINTR { throw Failure.failed }
            }
            if fds[1].revents != 0 {
                let n = bytes.withUnsafeBytes { raw in write(w,raw.baseAddress!.advanced(by:sent),bytes.count-sent) }
                if n > 0 { sent += n }
                else if errno != EAGAIN && errno != EINTR { throw Failure.failed }
            }
        }
        guard task.terminationStatus == 0, sent == bytes.count else { throw Failure.failed }
        guard let text = String(data:result,encoding:.utf8), FileDocument.isText(text),
              !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw Failure.invalid }
        return FileDocument.normalizeNewlines(text)
    }
}
