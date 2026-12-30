import Darwin
import Foundation

enum TerminalAppearance {
    static let filename = "terminal-appearance.ghostty"
    private static let sizeLimit = 64 * 1024
    private static let fontKeys: Set<String> = [
        "font-family", "font-family-bold", "font-family-italic", "font-family-bold-italic",
    ]
    private static let colorKeys: Set<String> = [
        "foreground", "cursor-color", "cursor-text", "selection-background", "selection-foreground",
    ]

    enum ImportError: LocalizedError {
        case invalidFile, unsupported

        var errorDescription: String? {
            switch self {
            case .invalidFile: localized("Choose a local UTF-8 configuration file of at most 64 KiB.")
            case .unsupported: localized("The file contains no supported appearance settings.")
            }
        }
    }

    static func store(from source: URL, at destination: URL) throws {
        let appearance = try Data(read(source).utf8)
        guard appearance.count <= sizeLimit else { throw ImportError.invalidFile }
        guard source.standardizedFileURL.resolvingSymlinksInPath()
                != destination.standardizedFileURL.resolvingSymlinksInPath() else { return }
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try appearance.write(to: destination, options: .atomic)
    }

    static func reset(at destination: URL) throws {
        guard unlink(destination.path) == 0 || errno == ENOENT else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Recheck the saved file before handing it to the engine's general config parser.
    static func withOverlay<T>(at source: URL?, _ load: (String?) -> T) -> T {
        guard let source, FileManager.default.fileExists(atPath: source.path) else { return load(nil) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Nomoo-Appearance-\(UUID().uuidString)", isDirectory: true)
        do {
            let config = try read(source, clearInheritedFonts: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let overlay = folder.appendingPathComponent("appearance")
            try Data(config.utf8).write(to: overlay, options: .withoutOverwriting)
            return load(overlay.path)
        } catch {
            fputs("Nomoo: Unable to load terminal appearance: \(error.localizedDescription)\n", stderr)
            return load(nil)
        }
    }

    static func read(_ url: URL, clearInheritedFonts: Bool = false) throws -> String {
        guard url.isFileURL else { throw ImportError.invalidFile }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= sizeLimit,
              let data = try input.read(upToCount: sizeLimit + 1), data.count <= sizeLimit,
              let source = String(data: data, encoding: .utf8) else { throw ImportError.invalidFile }
        return try filter(source, clearInheritedFonts: clearInheritedFonts)
    }

    private static func filter(_ source: String, clearInheritedFonts: Bool) throws -> String {
        var lines: [String] = []
        var fonts = Set<String>()
        for line in source.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let key = pair[0].trimmingCharacters(in: .whitespaces)
            let input = pair[1].trimmingCharacters(in: .whitespaces)
            let value = input.hasPrefix("\"") && input.hasSuffix("\"") && input.count >= 2
                ? String(input.dropFirst().dropLast()) : input
            guard let value = supportedValue(value, for: key) else { continue }
            if clearInheritedFonts, fontKeys.contains(key), fonts.insert(key).inserted {
                lines.append("\(key) = \"\"")
            }
            lines.append("\(key) = \(value)")
        }
        guard !lines.isEmpty else { throw ImportError.unsupported }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func supportedValue(_ value: String, for key: String) -> String? {
        if fontKeys.contains(key) {
            guard !value.isEmpty, value.utf8.count <= 256, !value.contains("\""), !value.contains("\\"),
                  value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return "\"\(value)\""
        }
        if key == "font-size", let size = Double(value), (6...72).contains(size) {
            return String(size)
        }
        if colorKeys.contains(key) { return hexColor(value) }
        if key == "palette" {
            let pair = value.split(separator: "=", maxSplits: 1)
            if pair.count == 2, let index = Int(pair[0].trimmingCharacters(in: .whitespaces)),
               (0...255).contains(index), let color = hexColor(pair[1].trimmingCharacters(in: .whitespaces)) {
                return "\(index)=\(color)"
            }
        }
        return nil
    }

    private static func hexColor(_ value: String) -> String? {
        let digits = value.hasPrefix("#") ? value.dropFirst() : value[...]
        guard digits.utf8.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return "#" + digits.lowercased()
    }
}
