import Darwin
import Foundation

struct FileDocument: Sendable {
    static let sizeLimit = 1024 * 1024

    enum OpenError: LocalizedError {
        case notRegular, symbolicLink, tooLarge, notUTF8, changed, readOnly, invalidText
        case invalidFilename, copyNeedsNewPath

        var errorDescription: String? {
            switch self {
            case .notRegular: localized("Only regular files can be edited here.")
            case .symbolicLink: localized("Symbolic links can be opened in an external app.")
            case .tooLarge: localized("The text panel supports files up to 1 MiB.")
            case .notUTF8: localized("The file is not UTF-8 text.")
            case .changed: localized("The file changed on disk. Your edits are still in the panel.")
            case .readOnly: localized("This file is read-only in Nomoo.")
            case .invalidText: localized("The edited document contains unsupported control characters.")
            case .invalidFilename: localized("Enter a filename in the same folder.")
            case .copyNeedsNewPath: localized("Choose a new filename. Nomoo leaves the original path untouched.")
            }
        }
    }

    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let mtimeSeconds: Int
        let mtimeNanoseconds: Int
        let ctimeSeconds: Int
        let ctimeNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            mtimeSeconds = info.st_mtimespec.tv_sec
            mtimeNanoseconds = info.st_mtimespec.tv_nsec
            ctimeSeconds = info.st_ctimespec.tv_sec
            ctimeNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private enum Newline { case lf, cr, crlf }
    private static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

    private struct DirectoryIdentity: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    let url: URL
    private(set) var text: String
    private(set) var isEditable: Bool
    mutating func restrictToPreview() { isEditable = false }
    private let newline: Newline
    private let hasBOM: Bool
    private let directory: DirectoryIdentity
    private var identity: Identity

    init(url: URL) throws {
        guard url.isLocalFileLocation else { throw OpenError.notRegular }
        let parent = try Self.openParent(of: url)
        defer { Darwin.close(parent) }
        let file = try Self.openFile(in: parent, name: url.lastPathComponent)
        defer { Darwin.close(file) }

        var input = try Self.read(file)
        let decoded = try Self.decode(&input.bytes)
        let blockedFlags = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND | SF_RESTRICTED)
        let allowsReplacement = input.info.st_flags & blockedFlags == 0 && input.info.st_mode & (S_ISUID | S_ISGID) == 0
        let writable = faccessat(parent, url.lastPathComponent, W_OK, AT_EACCESS) == 0
            && faccessat(parent, ".", W_OK | X_OK, AT_EACCESS) == 0

        self.url = url
        self.text = decoded.text
        self.isEditable = decoded.newline != nil && input.info.st_nlink == 1 && allowsReplacement && writable
        self.newline = decoded.newline ?? .lf
        self.hasBOM = decoded.hasBOM
        self.directory = DirectoryIdentity(try Self.fileStat(parent))
        self.identity = Identity(input.info)
    }

    func isDirty(_ edited: String) -> Bool {
        !text.utf8.elementsEqual(edited.utf8)
    }

    // A slow volume must not serialize all tabs or let a burst of saves spin
    // up an unbounded number of threads. The pane owns the order for its URL.
    private static let writes: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "dev.nomoo.file-writes"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    func writeSnapshot(_ edited: String, copyName: String? = nil,
                       completion: @escaping @MainActor @Sendable (Result<FileDocument, Error>) -> Void) {
        Self.writes.addOperation {
            let result = Result {
                if let copyName { return try self.saveAsNewFile(edited, named: copyName) }
                var next = self
                try next.save(edited)
                return next
            }
            FileIO.reply { completion(result) }
        }
    }

    mutating func save(_ edited: String) throws {
        guard isEditable else { throw OpenError.readOnly }
        let normalized = Self.normalizeNewlines(edited)
        guard isDirty(normalized) else { return }
        let data = try encode(normalized)

        // The directory descriptor keeps all file operations bound to the directory
        // that contains the snapshot, including when a path component is a symlink.
        let parent = try openOriginalParent()
        defer { Darwin.close(parent) }
        let name = url.lastPathComponent
        let existing = try openOriginal(in: parent)
        defer { Darwin.close(existing) }
        // Serialize competing Nomoo writers through the final rename, without blocking the UI.
        // External editors may ignore advisory locks, so both snapshot checks remain necessary.
        guard flock(existing, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw OpenError.changed }
            throw Self.systemError()
        }
        // Editable files have a reversible newline format. Rebuild the exact
        // disk bytes once per save so idle tabs only keep the normalized text.
        let original = diskBytes(text)
        try checkUnchanged(existing, against: original)

        identity = try publish(data, in: parent, named: name, replacing: (existing, original))
        text = normalized
    }

    func saveAsNewFile(_ edited: String, named name: String) throws -> FileDocument {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else {
            throw OpenError.invalidFilename
        }
        guard name.compare(url.lastPathComponent, options: [.caseInsensitive, .widthInsensitive]) != .orderedSame else {
            throw OpenError.copyNeedsNewPath
        }
        let normalized = Self.normalizeNewlines(edited)
        let data = try encode(normalized)
        let parent = try openOriginalParent()
        defer { Darwin.close(parent) }

        let copy = try publish(data, in: parent, named: name, replacing: nil)
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
        return FileDocument(url: destination, text: normalized, newline: newline, hasBOM: hasBOM,
                            directory: directory, identity: copy)
    }

    /// Both saves and conflict recovery stage a complete sibling file before publishing it.
    private func publish(_ data: [UInt8], in parent: Int32, named name: String,
                         replacing existing: (descriptor: Int32, bytes: [UInt8])?) throws -> Identity {
        let temporaryName = ".nomoo-\(UUID().uuidString).tmp"
        let temporary = openat(parent, temporaryName, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard temporary >= 0 else { throw Self.systemError() }
        var published = false
        defer {
            Darwin.close(temporary)
            if !published { unlinkat(parent, temporaryName, 0) }
        }

        try Self.write(data, to: temporary)
        if let existing {
            // Preserve permissions, extended attributes and ACLs only on in-place saves.
            let timestamps = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                              timespec(tv_sec: 0, tv_nsec: Int(UTIME_NOW))]
            guard fcopyfile(existing.descriptor, temporary, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0,
                  futimens(temporary, timestamps) == 0 else { throw Self.systemError() }
        } else if fchmod(temporary, 0o600) != 0 {
            throw Self.systemError()
        }
        guard fsync(temporary) == 0 else { throw Self.systemError() }

        if let existing {
            let latest = try openOriginal(in: parent)
            defer { Darwin.close(latest) }
            try checkUnchanged(latest, against: existing.bytes)
        }
        let currentParent = try openOriginalParent()
        defer { Darwin.close(currentParent) }
        if existing != nil {
            guard renameat(parent, temporaryName, parent, name) == 0 else { throw Self.systemError() }
        } else if renameatx_np(parent, temporaryName, parent, name, UInt32(RENAME_EXCL)) != 0 {
            if errno == EEXIST { throw OpenError.copyNeedsNewPath }
            throw Self.systemError()
        }
        published = true

        // Keep the identity of the exact file we published even if another program replaces it immediately.
        return Identity(try Self.fileStat(temporary))
    }

    private init(url: URL, text: String, newline: Newline, hasBOM: Bool, directory: DirectoryIdentity, identity: Identity) {
        self.url = url
        self.text = text
        self.isEditable = true
        self.newline = newline
        self.hasBOM = hasBOM
        self.directory = directory
        self.identity = identity
    }

    private func encode(_ normalized: String) throws -> [UInt8] {
        guard normalized.utf8.count <= Self.sizeLimit else { throw OpenError.tooLarge }
        guard Self.isText(normalized) else { throw OpenError.invalidText }
        let bytes = diskBytes(normalized)
        guard bytes.count <= Self.sizeLimit else { throw OpenError.tooLarge }
        return bytes
    }

    private func diskBytes(_ normalized: String) -> [UInt8] {
        if !hasBOM, newline == .lf { return Array(normalized.utf8) }
        var bytes = hasBOM ? Self.bom : []
        bytes.reserveCapacity(bytes.count + normalized.utf8.count)
        if newline == .lf {
            bytes.append(contentsOf: normalized.utf8)
        } else {
            for byte in normalized.utf8 {
                if byte == 10 {
                    bytes.append(13)
                    if newline == .cr { continue }
                }
                bytes.append(byte)
            }
        }
        return bytes
    }

    private func openOriginalParent() throws -> Int32 {
        let parent: Int32
        do {
            parent = try Self.openParent(of: url)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && [Int(ENOENT), Int(ENOTDIR)].contains(error.code) {
            throw OpenError.changed
        }
        do {
            guard DirectoryIdentity(try Self.fileStat(parent)) == directory else { throw OpenError.changed }
            return parent
        } catch {
            Darwin.close(parent)
            throw error
        }
    }

    private func openOriginal(in parent: Int32) throws -> Int32 {
        do {
            return try Self.openFile(in: parent, name: url.lastPathComponent)
        } catch OpenError.symbolicLink {
            throw OpenError.changed
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            throw OpenError.changed
        }
    }

    private func checkUnchanged(_ descriptor: Int32, against original: [UInt8]) throws {
        let current = try Self.read(descriptor, expected: identity)
        guard current.bytes == original else { throw OpenError.changed }
    }

    private static func openParent(of url: URL) throws -> Int32 {
        let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw systemError() }
        return directory
    }

    private static func openFile(in parent: Int32, name: String) throws -> Int32 {
        let file = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if file < 0 && errno == ELOOP { throw OpenError.symbolicLink }
        guard file >= 0 else { throw systemError() }
        return file
    }

    private static func fileStat(_ descriptor: Int32) throws -> stat {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw systemError() }
        return info
    }

    private static func read(_ descriptor: Int32, expected: Identity? = nil) throws -> (bytes: [UInt8], info: stat) {
        let info = try fileStat(descriptor)
        let identity = Identity(info)
        if let expected, identity != expected || info.st_nlink != 1 { throw OpenError.changed }
        guard info.st_mode & S_IFMT == S_IFREG else { throw OpenError.notRegular }
        guard info.st_size >= 0, info.st_size <= sizeLimit else { throw OpenError.tooLarge }

        // A spare byte detects growth and nonempty virtual files reporting size zero.
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size) + 1)
        try bytes.withUnsafeMutableBytes { buffer in
            guard let start = buffer.baseAddress else { throw OpenError.changed }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.read(descriptor, start.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { throw systemError() }
                if count == 0 { break }
                offset += count
            }
            guard offset == info.st_size else { throw OpenError.changed }
        }
        guard identity == Identity(try fileStat(descriptor)) else { throw OpenError.changed }
        bytes.removeLast()
        return (bytes, info)
    }

    private static func write(_ data: [UInt8], to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, start.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw systemError() }
                offset += count
            }
        }
    }

    // CR, LF and disallowed C0 controls can only occur as standalone UTF-8
    // bytes. Detect mixed endings and compact CRLF in the temporary read buffer.
    private static func decode(_ bytes: inout [UInt8]) throws -> (text: String, newline: Newline?, hasBOM: Bool) {
        let hasBOM = bytes.starts(with: bom)
        let start = hasBOM ? bom.count : 0
        var read = start, write = start
        var newline: Newline?
        var mixed = false
        while read < bytes.count {
            let byte = bytes[read]
            read += 1
            if byte == 13 || byte == 10 {
                var ending: Newline = byte == 13 ? .cr : .lf
                if ending == .cr, read < bytes.count, bytes[read] == 10 {
                    read += 1
                    ending = .crlf
                }
                if let newline, newline != ending { mixed = true }
                newline = ending
                bytes[write] = 10
            } else {
                guard byte >= 32 || byte == 9 else { throw OpenError.notUTF8 }
                if write != read - 1 { bytes[write] = byte }
            }
            write += 1
        }
        let body = bytes[start..<write]
        // String(bytes:encoding:) would strip a second, intentional U+FEFF.
        let format: Newline? = mixed ? nil : (newline ?? .lf)
        #if compiler(>=6.0)
        if #available(macOS 15, *) {
            guard let text = String(validating: body, as: UTF8.self) else { throw OpenError.notUTF8 }
            return (text, format, hasBOM)
        }
        #endif
        let text = String(decoding: body, as: UTF8.self)
        guard text.utf8.elementsEqual(body) else { throw OpenError.notUTF8 }
        return (text, format, hasBOM)
    }

    static func normalizeNewlines(_ text: String) -> String {
        guard text.utf8.contains(13) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    static func isText(_ text: String) -> Bool {
        !text.utf8.contains { $0 < 32 && $0 != 9 && $0 != 10 && $0 != 13 }
    }

    private static func systemError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
