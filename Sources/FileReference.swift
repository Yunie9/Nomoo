import Foundation

struct FileReference: Equatable {
    let url: URL
    let line: Int?

    private static let locationPattern = #"(?:#[Ll]0*([1-9][0-9]*)(?:[Cc:][0-9]+|-L?[0-9]+)?|:0*([1-9][0-9]*)(?:[:-]0*[1-9][0-9]*)?|\(([1-9][0-9]*)(?:,\s*[1-9][0-9]*)?\))"#
    private static let location = try! NSRegularExpression(pattern: locationPattern + "$")

    static func splitLocation(_ token: String) -> (name: String, line: Int)? {
        let raw = token as NSString
        guard let match = location.firstMatch(in: token, range: NSRange(location: 0, length: raw.length)) else { return nil }
        for i in 1..<match.numberOfRanges where match.range(at: i).location != NSNotFound {
            guard let line = Int(raw.substring(with: match.range(at: i))) else { return nil }
            return (raw.substring(to: match.range.location), line)
        }
        return nil
    }

    // Explicit selection may include hard wraps and box drawing from TUI panes.
    static func selectedReference(_ raw: String) -> String? {
        guard raw.utf8.count <= 4096, !raw.contains("\0") else { return nil }
        let rows = raw.split(whereSeparator: \.isNewline)
        guard rows.count <= 32 else { return nil }
        let gutter = CharacterSet(charactersIn: " \t│┃┆┊")
        var value = rows.map { $0.trimmingCharacters(in: gutter) }.joined()
        if value.hasPrefix("["), value.hasSuffix(")"), let marker = value.range(of: "](") {
            value = String(value[marker.upperBound...].dropLast())
        }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "`'\"<>“”"))
        return value.isEmpty ? nil : value
    }

    static func isPartialPath(_ token: String) -> Bool {
        guard token.utf8.count <= 4096, !token.contains("://"), !token.contains("@") else { return false }
        let name = ((splitLocation(token)?.name ?? token) as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, ext.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        // Decimal values and IP addresses have no file-like component.
        return name.contains(where: \.isLetter) || token.contains("/")
    }

    static func searchSeed(_ text: String) -> String? {
        guard let token = selectedReference(text), !token.contains("://") else { return nil }
        let path = splitLocation(token)?.name ?? token
        guard let name = path.split(separator: "/").last, name != ".", name != ".." else { return nil }
        return String(name) + token.dropFirst(path.count)
    }

    static func resolve(_ reference: String, relativeTo directory: URL) -> FileReference? {
        let token = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.utf8.count != reference.utf8.count, let exact = resolvePath(reference, relativeTo: directory) {
            return exact
        }
        return resolvePath(token, relativeTo: directory)
    }

    private static func resolvePath(_ token: String, relativeTo directory: URL) -> FileReference? {
        guard !token.isEmpty, !token.contains(where: { $0.isNewline || $0 == "\0" }) else { return nil }
        // Only a literal full path takes precedence over a line suffix. Never synthesize a
        // colon filename from an anchor: file#L12 and a sibling named file:12 may coexist.
        if let url = existingURL(token, relativeTo: directory) { return FileReference(url: url, line: nil) }
        guard let location = splitLocation(token),
              let url = existingURL(location.name, relativeTo: directory) else { return nil }
        return FileReference(url: url, line: location.line)
    }

    private static func existingURL(_ path: String, relativeTo directory: URL) -> URL? {
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath,
                      relativeTo: directory).standardizedFileURL
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

extension FileReference {
    static func destination(_ text: String, relativeTo directory: URL) -> FileReference? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains(where: { $0.isNewline || $0 == "\0" }) else { return nil }
        if let url = URL(string: raw), let scheme = url.scheme?.lowercased() {
            if ["http", "https"].contains(scheme), url.host?.isEmpty == false {
                return FileReference(url: url, line: nil)
            }
            if scheme == "file" {
                guard url.isLocalFileLocation else { return nil }
                guard let file = resolvePath(url.path, relativeTo: directory) else { return nil }
                if let fragment = url.fragment, let anchor = splitLocation("#" + fragment), anchor.name.isEmpty {
                    return FileReference(url: file.url, line: anchor.line)
                }
                return file
            }
        }
        return resolve(text, relativeTo: directory)
    }

    // Use a UTF-16 offset for both TextKit and terminal text before the clicked cell.
    static func token(in text: String, at offset: Int) -> String? {
        match(in: text, at: offset)?.text
    }

    static func match(in text: String, at offset: Int) -> (text: String, range: NSRange)? {
        let source = text as NSString
        guard offset >= 0, offset < source.length else { return nil }
        let line = source.lineRange(for: NSRange(location: offset, length: 0))
        let local = source.substring(with: line) as NSString
        let position = offset - line.location
        for match in tokens.matches(in: local as String, range: NSRange(location: 0, length: local.length))
            where NSLocationInRange(position, match.range) {
            var result = local.substring(with: match.range)
            if let first = result.first, ["\"", "'", "`"].contains(String(first)), let end = result.lastIndex(of: first), end != result.startIndex {
                result.remove(at: end)
                result.removeFirst()
            }
            while let last = result.last, ".,;:!?，。；！：".contains(last) { result.removeLast() }
            for (left, right) in [("(", ")"), ("[", "]"), ("{", "}")] {
                if result.hasPrefix(left) { result.removeFirst() }
                if result.hasSuffix(right), result.components(separatedBy: right).count > result.components(separatedBy: left).count {
                    result.removeLast()
                }
            }
            guard !result.isEmpty else { return nil }
            var range = local.range(of: result, options: .literal, range: match.range)
            if range.location == NSNotFound { range = match.range }
            guard NSLocationInRange(position, range) else { return nil }
            range.location += line.location
            return (result, range)
        }
        return nil
    }

    private static let tokens = try! NSRegularExpression(
        pattern: #"(?:"[^"\n]+"|'[^'\n]+'|`[^`\n]+`)\#(locationPattern)?|[^\s<>"'`]+"#)
}

struct OpenCommands {
    enum Invalid: Error { case rule(Int) }
    private var commands: [String: [String]] = [:]

    init() {}

    init(_ source: String, appendTarget: Bool = true) throws {
        for (i, raw) in source.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let invalid = Invalid.rule(i + 1)
            guard let equal = line.firstIndex(of: "=") else { throw invalid }
            let keys = line[..<equal].components(separatedBy: ",")
            var args = [String](), word = ""
            var quote: Character?
            for c in line[line.index(after: equal)...] {
                if let delimiter = quote {
                    if c == delimiter { quote = nil } else { word.append(c) }
                } else if c == "\"" || c == "'" { quote = c }
                else if c.isWhitespace {
                    if !word.isEmpty { args.append(word); word = "" }
                } else { word.append(c) }
            }
            if !word.isEmpty { args.append(word) }
            guard quote == nil, let program = args.first, !program.contains("{"),
                  !program.hasPrefix("-"), !line.contains("\0"),
                  !program.contains("/") || program.hasPrefix("/") else { throw invalid }
            if appendTarget && !args.contains(where: { $0.contains("{target}") }) { args.append("{target}") }
            for key in keys {
                let suffix = key.trimmingCharacters(in: .whitespaces).lowercased()
                let name = suffix == "url" || suffix.hasPrefix(".") ? suffix : "." + suffix
                guard name != ".", !name.contains(where: { $0.isWhitespace || $0 == "/" }),
                      commands[name] == nil else { throw invalid }
                commands[name] = args
            }
        }
    }

    func arguments(for url: URL, line: Int?) -> [String]? {
        var key = "url"
        if url.isFileURL {
            guard url.isLocalFileLocation else { return nil }
            let name = url.lastPathComponent.lowercased()
            guard let suffix = commands.keys.filter({ $0.hasPrefix(".") && name.hasSuffix($0) })
                .max(by: { $0.count < $1.count }) else { return nil }
            key = suffix
        }
        guard let args = commands[key] else { return nil }
        let target = url.isFileURL ? url.path : url.absoluteString
        return args.map {
            $0.replacingOccurrences(of: "{line}", with: String(line ?? 1))
                .replacingOccurrences(of: "{target}", with: target)
        }
    }
}

/// One pointer hit, including any continuation rows. Never cache file existence across clicks.
final class ReferenceFinder {
    typealias Hit = (text: String, range: NSRange)
    private let directory: URL
    private var checked = [String: Bool]()
    private var remaining = 32
    private lazy var root: URL? = {
        var current = directory.standardizedFileURL
        for _ in 0..<8 {
            if current.path == "/" { break }
            if exists(current.appendingPathComponent(".git")) { return current }
            current.deleteLastPathComponent()
        }
        return nil
    }()

    private let workspaceRoot: URL?
    init(_ directory: URL, workspaceRoot: URL? = nil) {
        self.directory = directory
        self.workspaceRoot = workspaceRoot
    }

    private func exists(_ url: URL) -> Bool {
        let path = url.path
        if let cached = checked[path] { return cached }
        guard remaining > 0 else { return false }
        remaining -= 1
        let found = FileManager.default.fileExists(atPath: path)
        checked[path] = found
        return found
    }

    private static let words = try! NSRegularExpression(pattern: #"[^\s<>"'`│┃┆┊，。；：！？【】「」]+"#)
    private static let boundary = try! NSRegularExpression(pattern: #"[=\[(,;]|:(?![0-9/])"#)

    func selectedTarget(_ token: String) -> String? { target(token, fallback: true) }

    private func target(_ token: String, fallback: Bool) -> String? {
        guard !token.isEmpty, token.utf8.count <= 4096, !token.contains("\0") else { return nil }
        if token.contains("://") {
            guard let scheme = URL(string: token)?.scheme?.lowercased(),
                  ["http", "https", "file"].contains(scheme),
                  FileReference.destination(token, relativeTo: directory) != nil else { return nil }
            return token
        }
        guard token != ".", token != "..", !token.hasPrefix("//"),
              !token.hasPrefix("~") || token.hasPrefix("~/") else { return nil }
        let raw = token as NSString
        let suffix = FileReference.splitLocation(token)
        let name = suffix?.name ?? token
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let tail = raw.substring(from: (name as NSString).length)
        func find(_ path: String, in base: URL) -> String? {
            func url(_ value: String) -> URL {
                let expanded = value.hasPrefix("~/") ? (value as NSString).expandingTildeInPath : value
                return URL(fileURLWithPath: expanded, isDirectory: false, relativeTo: base).standardizedFileURL
            }
            let full = url(path + tail)
            if exists(full) { return full.absoluteString }
            guard let line = suffix?.line, exists(url(path)) else { return nil }
            return url(path).absoluteString + "#L\(line)"
        }
        if let value = find(name, in: directory) { return value }
        if name.contains("\\ "), let value = find(name.replacingOccurrences(of: "\\ ", with: " "), in: directory) {
            return value
        }
        guard fallback, !name.hasPrefix("/"), !name.hasPrefix("~"),
              !name.split(separator: "/").contains("..") else { return nil }
        if name.contains("/"), !name.hasPrefix("./") {
            if let root, root.path != directory.path, let value = find(name, in:root) { return value }
            if name.count > 2 && (name.hasPrefix("a/") || name.hasPrefix("b/")),
               let value = find(String(name.dropFirst(2)), in:root ?? directory) { return value }
        }
        guard let workspaceRoot, workspaceRoot.path != directory.path,
              name.contains("/") || name.contains(".") else { return nil }
        return find(name, in:workspaceRoot)
    }

    // Reuse the same boundaries for hover and click, without looking up files.
    static func searchHit(in text: String, at offset: Int, spanning joins: [Int] = []) -> Hit? {
        guard text.utf16.count <= 8192,
              let token = FileReference.match(in: text, at: offset),
              !token.text.contains("://") else { return nil }
        let source = text as NSString
        var range = token.range
        if !token.text.contains(" ") {
            guard let word = words.matches(in: text, range: range).first(where: {
                NSLocationInRange(offset, $0.range)
            }) else { return nil }
            range = word.range
            for split in boundary.matches(in: text, range: range) {
                let end = NSMaxRange(range)
                if split.range.location >= offset {
                    range.length = split.range.location - range.location
                    break
                }
                let start = NSMaxRange(split.range)
                range = NSRange(location: start, length: end - start)
            }
        }
        let value = range == token.range ? token.text : source.substring(with: range)
        guard NSLocationInRange(offset, range), FileReference.isPartialPath(value),
              joins.allSatisfy({ range.location < $0 && NSMaxRange(range) > $0 }) else { return nil }
        return (value, range)
    }

    func match(in text: String, at offset: Int, spanning joins: [Int] = []) -> Hit? {
        let source = text as NSString
        guard offset >= 0, offset < source.length else { return nil }
        let line = source.lineRange(for: NSRange(location: offset, length: 0))
        guard line.length <= 8192 else { return nil }
        let local = source.substring(with: line) as NSString
        let pos = offset - line.location
        let all = NSRange(location: 0, length: local.length)
        func hit(_ token: String, _ range: NSRange, fallback: Bool = true) -> Hit? {
            guard NSLocationInRange(pos, range),
                  joins.isEmpty || (!token.contains("://") && (token.contains("/") || token.contains("."))),
                  joins.allSatisfy({ range.location < $0 && NSMaxRange(range) > $0 }),
                  let value = target(token, fallback: fallback) else { return nil }
            return (value, NSRange(location: line.location + range.location, length: range.length))
        }
        let string = local as String
        let base = FileReference.match(in: string, at: pos)
        // Respect quoted references and their line suffixes as a unit.
        if let base, base.text.contains(" ") || local.substring(with: base.range) != base.text {
            if let result = hit(base.text, base.range) { return result }
        }
        let parts = Self.words.matches(in: string, range: all).map(\.range)
        guard let index = parts.firstIndex(where: { NSMaxRange($0) > pos }) else { return nil }
        var ranges = [NSRange]()
        if let base, !base.text.contains("://"), !base.text.contains(" ") { ranges.append(base.range) }
        func add(_ span: NSRange) {
            let raw = local.substring(with: span)
            var value = raw[...]
            while let c = value.first, "([{".contains(c) { value.removeFirst() }
            while let c = value.last, ".,;:!?]}".contains(c) { value.removeLast() }
            if value.last == ")", value.filter({ $0 == ")" }).count > value.filter({ $0 == "(" }).count {
                value.removeLast()
            }
            guard !value.isEmpty else { return }
            let range = NSRange(value.startIndex..<value.endIndex, in: raw)
            ranges.append(NSRange(location: span.location + range.location, length: range.length))
        }
        let part = parts[index]
        add(part)
        let word = local.substring(with: part)
        if !word.contains("://") {
            var start = part.location
            for split in Self.boundary.matches(in: string, range: part).prefix(12) {
                if split.range.location >= pos {
                    add(NSRange(location: start, length: split.range.location - start))
                    break
                }
                start = NSMaxRange(split.range)
                add(NSRange(location: start, length: NSMaxRange(part) - start))
            }
        } else if let scheme = word.range(of: #"(?:https?|file)://"#, options: .regularExpression) {
            let skip = NSRange(word.startIndex..<scheme.lowerBound, in: word).length
            add(NSRange(location: part.location + skip, length: part.length - skip))
        }
        // A small window covers unquoted paths with spaces without joining arbitrary prose.
        for left in max(0, index - 3)...index {
            for right in index...min(parts.count - 1, left + 3) where right > left {
                let span = NSUnionRange(parts[left], parts[right])
                let value = local.substring(with: span)
                guard value.contains(".") || value.contains("/"), !value.contains("://"),
                      !value.contains("  "), value.split(separator: " ").count == right - left + 1,
                      !value.contains(where: { $0.isNewline }) else { continue }
                add(span)
            }
        }
        var seen = Set<NSRange>()
        let candidates = ranges.filter { NSLocationInRange(pos, $0) && seen.insert($0).inserted }
            .sorted { $0.length > $1.length }
        for range in candidates {
            if let result = hit(local.substring(with: range), range, fallback: false) { return result }
        }
        for range in candidates {
            let value = local.substring(with: range)
            guard value.contains("/") || (workspaceRoot != nil && value.contains(".")),
                  !value.contains("://") else { continue }
            if let result = hit(value, range) { return result }
        }
        return nil
    }
}
