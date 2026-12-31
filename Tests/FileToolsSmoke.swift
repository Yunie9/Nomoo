import AppKit
import Darwin

enum TestFailure: Error { case bad(String) }

func check(_ condition: Bool, _ name: String) throws {
    if !condition { throw TestFailure.bad(name) }
}

func rejects(_ name: String, _ test: () throws -> Void) throws {
    do { try test() }
    catch { return }
    throw TestFailure.bad(name)
}

@MainActor
private func checkAsyncSaves(in fixture: URL) throws {
    _ = NSApplication.shared
    let root = fixture.appendingPathComponent("async-save", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("draft.txt")
    try Data("original".utf8).write(to: url)
    // Two windows start with the same disk revision. Only one may publish.
    let shared = root.appendingPathComponent("shared.txt")
    try Data("base".utf8).write(to: shared)
    var winners = [String]()
    var conflicts = 0
    var responses = 0
    let revisions = try [FileDocument(url: shared), FileDocument(url: shared)]
    for (revision, text) in zip(revisions, ["left", "right"]) {
        revision.writeSnapshot(text) { result in
            responses += 1
            switch result {
            case .success: winners.append(text)
            case .failure(FileDocument.OpenError.changed): conflicts += 1
            default: break
            }
        }
    }
    let saveDeadline = Date().addingTimeInterval(5)
    while responses < 2, Date() < saveDeadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    let published = try String(contentsOf: shared, encoding: .utf8)
    try check(winners == [published] && conflicts == 1, "overlapping saves did not preserve the winner")
    try FileManager.default.removeItem(at: shared)
    let container = NSView(frame: .zero)
    let pane = DocumentPane(document: try FileDocument(url: url), frame: .zero,
                            host: MonacoHost(container: container), isMarkdown: false, line: nil)
    defer { pane.closeDocument() }
    func finish(_ mode: RunLoop.Mode = .default) throws {
        let deadline = Date().addingTimeInterval(5)
        while pane.isSaving, Date() < deadline {
            RunLoop.main.run(mode: mode, before: Date().addingTimeInterval(0.01))
        }
        try check(!pane.isSaving, "save reply missing in \(mode.rawValue)")
    }

    // Deliver another edit in the same main-thread turn. A synchronous write
    // or a reply that replaces the live draft fails without relying on disk speed.
    pane.receiveDraft("first")
    var saved: Bool?
    pane.save { saved = $0 }
    try check(pane.isSaving && saved == nil, "save blocked the caller")
    pane.receiveDraft("original")
    var reclaimed = false
    pane.onReclaim = { _ in reclaimed = true }
    pane.reclaimIfUnused()
    var drained: Bool?
    FileEditorInput.drain([pane]) { drained = $0 }
    try check(!reclaimed && drained == nil, "undo let an in-flight write close early")
    try finish(.modalPanel)
    try check(saved == false && drained == false && pane.dirty && pane.draft == "original" && !reclaimed,
              "in-flight undo lost its draft")
    try check(try Data(contentsOf: url) == Data("first".utf8), "wrong saved version")

    pane.receiveDraft("second")
    pane.save { _ in }
    pane.receiveDraft("third")
    pane.save { saved = $0 }
    pane.receiveDraft("fourth")
    try finish()
    try check(try Data(contentsOf: url) == Data("third".utf8) && saved == false && pane.dirty &&
              pane.draft == "fourth", "overlapping saves did not preserve the last explicit revision")

    let other = DocumentPane(document: try FileDocument(url: url), frame: .zero,
                             host: MonacoHost(container: container), isMarkdown: false, line: nil)
    defer { other.closeDocument() }
    try Data("external".utf8).write(to: url, options: .atomic)
    let copy = root.appendingPathComponent("copy.txt")
    // The second pane cancels before the first one has chosen a new name.
    // The batch must remember that cancellation after the first save succeeds.
    var reply: ((String?) -> Void)?
    pane.onConflict = { _, choose in reply = choose }
    other.receiveDraft("other")
    other.onConflict = { _, choose in choose(nil) }
    pane.save { saved = $0 }
    pane.receiveDraft("fifth")
    var queuedSave: Bool?
    pane.save { queuedSave = $0 }
    other.save { _ in }
    drained = nil
    FileEditorInput.drain([pane, other]) { drained = $0 }
    let deadline = Date().addingTimeInterval(5)
    while (reply == nil || other.isSaving), Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    try check(reply != nil && !other.isSaving && other.dirty, "second conflict did not cancel")
    reply?(copy.lastPathComponent)
    try finish()
    try check(drained == false, "batch ignored canceled save")
    try check(try Data(contentsOf: copy) == Data("fifth".utf8) && Data(contentsOf: url) == Data("external".utf8)
              && pane.fileURL == copy && !pane.dirty && saved == true && queuedSave == true,
              "conflict copy must use the last explicitly saved draft")

    // A conflict is not permission to copy unreviewed input or a stale revision.
    try Data("another external edit".utf8).write(to: copy, options: .atomic)
    let stale = root.appendingPathComponent("stale.txt")
    pane.onConflict = { [unowned pane] _, choose in
        pane.receiveDraft("late edit")
        choose(stale.lastPathComponent)
    }
    pane.receiveDraft("sixth")
    pane.save { saved = $0 }
    pane.receiveDraft("seventh")
    pane.save { queuedSave = $0 }
    try finish()
    try check(saved == false && queuedSave == false && pane.dirty && pane.draft == "late edit"
              && pane.fileURL == copy && !FileManager.default.fileExists(atPath: stale.path),
              "stale copy approval must preserve the current draft")
    try check(try Data(contentsOf: copy) == Data("another external edit".utf8), "external edit was overwritten")
    print("PASS: asynchronous save, modal reply, pending undo, close barrier, overlapping edits and conflict copy")
}

@MainActor
func run() throws {
    let commands = try OpenCommands("""
    # commented out
    url = /usr/bin/open -a "Google Chrome"
    .swift, .rs = code --goto "{target}:{line}"
    """)
    let link = URL(string: "https://example.org/a?x=1&b=2")!
    try check(commands.arguments(for: link, line: nil) == ["/usr/bin/open", "-a", "Google Chrome", link.absoluteString], "URL command")
    let code = URL(fileURLWithPath: "/tmp/a b;$(echo test).SWIFT")
    try check(commands.arguments(for: code, line: 8) == ["code", "--goto", code.path + ":8"], "literal filename in one argument")
    try check(commands.arguments(for: URL(fileURLWithPath: "/tmp/test.md"), line: nil) == nil, "default inline")
    let multi = try OpenCommands("gz = tool\ntar.gz = archive")
    try check(multi.arguments(for: URL(fileURLWithPath: "/tmp/a.tar.gz"), line: nil)?.first == "archive", "longest suffix")
    let args = try OpenCommands(".swift = /usr/bin/printf %s").arguments(for: code, line: nil)!
    let probe = Process()
    let output = Pipe()
    probe.executableURL = URL(fileURLWithPath: args[0])
    probe.arguments = Array(args.dropFirst())
    probe.standardOutput = output
    try probe.run()
    probe.waitUntilExit()
    try check(probe.terminationStatus == 0 && output.fileHandleForReading.readDataToEndOfFile() == Data(code.path.utf8), "literal process argument")
    try rejects("duplicate command") { _ = try OpenCommands(".MD = a\n.md = b") }
    try rejects("unclosed quote") { _ = try OpenCommands("url = open 'a") }
    try check(FileReference.token(in: "参见 \"file name.swift\":27:3 结束", at: 9) == "file name.swift:27:3", "quoted path")
    try check(FileReference.token(in: "(https://example.org/a?q=1&x=2).", at: 12) == "https://example.org/a?q=1&x=2", "URL punctuation")
    let files = FileManager.default
    let fixture = files.temporaryDirectory.appendingPathComponent("nomoo-file-test-\(UUID())", isDirectory: true)
    try files.createDirectory(at: fixture, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: fixture) }
    try checkAsyncSaves(in: fixture)
    let url = fixture.appendingPathComponent("test.md")
    let old = Data([0xEF, 0xBB, 0xBF]) + Data("old\r\nfinal".utf8)
    try old.write(to: url)
    try files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)

    // A remote URL must never address the same path on the local machine.
    var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)!
    parts.host = "remote.example"
    try rejects("remote file URL opened as a local file") { _ = try FileDocument(url: parts.url!) }
    try check(FileReference.destination(parts.url!.absoluteString, relativeTo: fixture) == nil, "remote file reference")
    parts.scheme = "https"
    try rejects("network URL opened as a local file") { _ = try FileDocument(url: parts.url!) }
    parts.scheme = "file"
    parts.host = "localhost"
    try check(try FileDocument(url: parts.url!).text == "old\nfinal", "explicit localhost file URL")

    let literal = fixture.appendingPathComponent("file%00.md")
    try old.write(to: literal)
    try check(try FileDocument(url: literal).text == "old\nfinal", "literal percent filename")
    let nul = URL(string: literal.absoluteString.replacingOccurrences(of: "%2500", with: "%00"))!
    try rejects("encoded NUL opened a different file") { _ = try FileDocument(url: nul) }
    try files.removeItem(at: literal)
    var document = try FileDocument(url: url)
    try check(document.isEditable && document.text == "old\nfinal", "open UTF-8 BOM and CRLF")
    try document.save("new\nfinal")
    var saved = try Data(contentsOf: url)
    try check(saved == Data([0xEF, 0xBB, 0xBF]) + Data("new\r\nfinal".utf8), "round trip CRLF, BOM, and no final newline")
    var permissions = try files.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    try check(permissions == 0o640, "permissions preserved")
    try document.save("one\ntwo\n")
    saved = try Data(contentsOf: url)
    try check(saved == Data([0xEF, 0xBB, 0xBF]) + Data("one\r\ntwo\r\n".utf8), "consecutive saves retain ending")
    permissions = try files.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    try check(permissions == 0o640, "second save preserves permissions")

    // Hold the same lock as a competing writer, with no timing assumptions.
    do {
        let holder = open(url.path, O_RDONLY | O_CLOEXEC)
        try check(holder >= 0, "open second writer")
        defer { close(holder) }
        try check(flock(holder, LOCK_EX | LOCK_NB) == 0, "hold concurrent writer lock")
        do {
            try document.save("overlap")
            throw TestFailure.bad("accepted a competing save")
        } catch FileDocument.OpenError.changed {}
        try check(try Data(contentsOf: url) == saved && document.isDirty("overlap"), "busy save preserves file and draft")
    }
    try document.save("retry\n")
    try check(!document.isDirty("retry\n"), "save after the other writer releases the lock")

    let external = Data("external content\n".utf8)
    try external.write(to: url, options: .atomic)
    try rejects("external replace accepted") { try document.save("overwrite") }
    saved = try Data(contentsOf: url)
    try check(saved == external, "external replace retained")

    let copyURL = fixture.appendingPathComponent("draft.md")
    let occupied = Data("another writer owns this path".utf8)
    try occupied.write(to: copyURL)
    try rejects("recovery overwrote existing destination") { _ = try document.saveAsNewFile("draft", named: copyURL.lastPathComponent) }
    try check(try Data(contentsOf: copyURL) == occupied, "existing copy destination retained")
    try files.removeItem(at: copyURL)
    try files.createSymbolicLink(at: copyURL, withDestinationURL: url)
    try rejects("recovery replaced a symbolic link") { _ = try document.saveAsNewFile("draft", named: copyURL.lastPathComponent) }
    try check(try files.destinationOfSymbolicLink(atPath: copyURL.path) == url.path, "destination link retained")
    try files.removeItem(at: copyURL)

    var copy = try document.saveAsNewFile("draft\nfinal", named: copyURL.lastPathComponent)
    let draft = Data([0xEF, 0xBB, 0xBF]) + Data("draft\r\nfinal".utf8)
    try check(copy.url == copyURL && !copy.isDirty("draft\nfinal"), "recovery retargets the clean document")
    try check(try Data(contentsOf: copyURL) == draft, "recovery preserves BOM, CRLF, and missing final newline")
    try check(try Data(contentsOf: url) == external, "recovery leaves external replacement intact")
    let copyPermissions = try files.attributesOfItem(atPath: copyURL.path)[.posixPermissions] as? Int
    try check(copyPermissions == 0o600, "recovery file uses owner-only mode")
    try copy.save("more\n")
    try check(try Data(contentsOf: copyURL) == Data([0xEF, 0xBB, 0xBF]) + Data("more\r\n".utf8),
              "subsequent save updates the copy")
    try check(try Data(contentsOf: url) == external, "subsequent save leaves original intact")

    try files.removeItem(at: url)
    do {
        try document.save("draft")
        throw TestFailure.bad("deletion accepted")
    } catch FileDocument.OpenError.changed {}
    try rejects("recovery recreated the original") { _ = try document.saveAsNewFile("draft", named: url.lastPathComponent) }
    try rejects("recovery accepted a path") { _ = try document.saveAsNewFile("draft", named: "nested/file.txt") }
    try check(!files.fileExists(atPath: url.path), "deleted original stays deleted")
    try check(try files.contentsOfDirectory(atPath: fixture.path) == ["draft.md"], "failed recoveries leave no staging files")
    try external.write(to: url)

    document = try FileDocument(url: url)
    let editedInPlace = Data("external rewrite on the same inode".utf8)
    try editedInPlace.write(to: url)
    try rejects("external in-place rewrite accepted") { try document.save("overwrite") }
    saved = try Data(contentsOf: url)
    try check(saved == editedInPlace, "external in-place rewrite retained")

    document = try FileDocument(url: url)
    let target = fixture.appendingPathComponent("target")
    try Data("protected".utf8).write(to: target)
    try files.removeItem(at: url)
    try files.createSymbolicLink(at: url, withDestinationURL: target)
    try rejects("open symbolic link for edits") { _ = try FileDocument(url: url) }
    try rejects("save through symbolic link") { try document.save("overwrite") }
    saved = try Data(contentsOf: target)
    try check(saved == Data("protected".utf8), "symbolic link target retained")

    let mixed = fixture.appendingPathComponent("mixed")
    try Data("a\nb\r\nc".utf8).write(to: mixed)
    let mixedDoc = try FileDocument(url: mixed)
    try check(!mixedDoc.isEditable && mixedDoc.text == "a\nb\nc", "mixed line endings remain read-only")
    let bom = Data([0xEF, 0xBB, 0xBF])
    let withMarker = bom + Data("\u{feff}body\r".utf8)
    try withMarker.write(to: mixed)
    var markerDocument = try FileDocument(url: mixed)
    try markerDocument.save(markerDocument.text + "after")
    try check(try Data(contentsOf: mixed) == withMarker + Data("after".utf8), "a leading U+FEFF after the BOM is text")
    // The conflict baseline must reproduce the exact bytes even when Swift
    // considers two different Unicode representations equivalent.
    for ending in ["\n", "\r", "\r\n"] {
        let original = "e\u{301}\t银河" + ending + ending
        var payload = Data(original.utf8)
        try payload.write(to: mixed)
        var roundTrip = try FileDocument(url: mixed)
        try check(roundTrip.isEditable && roundTrip.isDirty("é\t银河\n\n"), "byte-accurate editor baseline")
        try roundTrip.save(roundTrip.text + "next\n")
        payload.append(contentsOf: ("next" + ending).utf8)
        try check(try Data(contentsOf: mixed) == payload, "preserve Unicode and consecutive line endings")
    }
    try Data().write(to: mixed)
    var empty = try FileDocument(url: mixed)
    try empty.save("filled")
    try empty.save("")
    try check(try Data(contentsOf: mixed).isEmpty, "empty read and consecutive empty save")
    try Data("a\r\rb\n".utf8).write(to: mixed)
    let crMixed = try FileDocument(url: mixed)
    try check(!crMixed.isEditable && crMixed.text == "a\n\nb\n", "mixed CR and LF remain read-only")
    let maximum = String(repeating: "x", count: FileDocument.sizeLimit - bom.count)
    let limitBytes = bom + Data(maximum.utf8)
    try limitBytes.write(to: mixed)
    var limit = try FileDocument(url: mixed)
    try check(limit.isEditable && !limit.isDirty(maximum), "exactly 1 MiB including BOM")
    try rejects("BOM omitted from save limit") { try limit.save(maximum + "x") }
    try check(try Data(contentsOf: mixed) == limitBytes, "oversize draft leaves disk unchanged")

    let binary = fixture.appendingPathComponent("binary")
    try Data([0x61, 0xC3, 0x28]).write(to: binary)
    try rejects("malformed UTF-8 accepted") { _ = try FileDocument(url: binary) }
    try Data([0x41, 0x00, 0x42]).write(to: binary)
    try rejects("binary accepted") { _ = try FileDocument(url: binary) }
    try Data(count: FileDocument.sizeLimit + 1).write(to: binary)
    try rejects("oversize accepted") { _ = try FileDocument(url: binary) }

    let report = fixture.appendingPathComponent("含有空格 report.md")
    try Data("first\nsecond\n".utf8).write(to: report)
    let kotlin = "extension/storage-s3/src/main/kotlin/example/storage/s3/S3StorageService.kt"
    let service = fixture.appendingPathComponent(kotlin)
    try files.createDirectory(at: service.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.createDirectory(at: fixture.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try Data().write(to: service)
    let subdir = fixture.appendingPathComponent("extension", isDirectory: true)
    for sample in ["\(kotlin)#L138", "修改了文件：\(kotlin)#L138。", "[查看源码](\(kotlin)#L138)",
                   "path=\(kotlin):138:7: error", "b/\(kotlin)#L138-L141", "\(kotlin)(138,7)"] {
        for marker in ["storage-s3", "S3StorageService", "138"] {
            let offset = (sample as NSString).range(of: marker).location
            let hit = ReferenceFinder(subdir).match(in: sample, at: offset)
            let result = hit.flatMap { FileReference.destination($0.text, relativeTo: subdir) }
            try check(result?.url.path == service.path && result?.line == 138, "agent \(sample) at \(marker)")
        }
    }
    for sample in ["修改了文件：\(kotlin)#L138", "missing/\(kotlin)", "file://remote/\(kotlin)", "\(kotlin)#L0"] {
        try check(ReferenceFinder(fixture).match(in: sample, at: 1) == nil, "reject \(sample)")
    }
    for sample in ["missing/\(kotlin)", "file://remote/\(kotlin)", "\(kotlin)#L0", "\(kotlin):0:1"] {
        let pos = (sample as NSString).range(of: "S3StorageService").location
        try check(ReferenceFinder(fixture).match(in: sample, at: pos) == nil, "no basename fallback \(sample)")
    }
    for sample in ["https://example.org/path?q=1&ref=2，继续", "[文档](https://example.org/path?q=1&ref=2)"] {
        let pos = (sample as NSString).range(of: "ref").location
        try check(ReferenceFinder(fixture).match(in: sample, at: pos)?.text == "https://example.org/path?q=1&ref=2", "URL boundaries")
    }
    let short = fixture.appendingPathComponent("report.md")
    try Data().write(to: short)
    for sample in ["含有空格 report.md:2", "含有空格\\ report.md:2", "\"含有空格 report.md\":2"] {
        let pos = (sample as NSString).range(of: "report").location
        let match = ReferenceFinder(fixture).match(in: sample, at: pos)
        try check(match.flatMap { FileReference.destination($0.text, relativeTo: fixture) }?.url.path == report.path, "prefer longest valid path")
    }
    try files.removeItem(at: short)
    let spaced = "打开 含有空格 report.md:2 结束"
    let hit = ReferenceFinder(fixture).match(in: spaced, at: 10)
    try check(hit.flatMap { FileReference.destination($0.text, relativeTo: fixture) }?.line == 2, "unquoted spaces")
    try check(FileReference.destination(report.absoluteString + "#L7", relativeTo: fixture)?.line == 7, "file URL line anchor")
    try check(FileReference.resolve("含有空格 report.md:2:7", relativeTo: fixture) == FileReference(url: report, line: 2),
              "file reference uses line before column")
    try check(FileReference.resolve("  \(report.path):2\n", relativeTo: fixture) == FileReference(url: report, line: 2),
              "file reference resolves an absolute path with a line")
    try check(FileReference.resolve("含有空格 report.md:0:7", relativeTo: fixture) == nil, "invalid line is rejected")
    try check(FileReference.resolve("missing.md:2:7", relativeTo: fixture) == nil, "missing path is rejected")
    let colon = fixture.appendingPathComponent("含有空格 report.md:2")
    try Data().write(to: colon)
    try check(FileReference.resolve("含有空格 report.md:2", relativeTo: fixture) == FileReference(url: colon, line: nil),
              "literal colon filename wins over a line suffix")
    for token in ["含有空格 report.md#L2", "含有空格 report.md#L2-L8", report.absoluteString + "#L2-L8",
                  "含有空格 report.md:002:07", "含有空格 report.md(2, 7)"] {
        try check(FileReference.destination(token, relativeTo: fixture) == FileReference(url: report, line: 2),
                  "explicit line anchor never resolves to a colon sibling")
    }
    let quoted = "\"含有空格 report.md\"#L2-L8"
    let quoteHit = ReferenceFinder(fixture).match(in: quoted, at: (quoted as NSString).range(of: "L2").location)
    try check(quoteHit.flatMap { FileReference.destination($0.text, relativeTo: fixture) } == FileReference(url: report, line: 2),
              "quoted path and line range form a single reference")
    let trailing = fixture.appendingPathComponent("含有空格 report.md ")
    try Data().write(to: trailing)
    for reference in [trailing.absoluteString, trailing.path] {
        try check(FileReference.destination(reference, relativeTo: fixture)?.url == trailing,
                  "literal trailing space disambiguates neighboring files")
    }

    let addressedFile = fixture.appendingPathComponent("含有空格 #%.md")
    let suite = "nomoo-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let receiver = fixture.appendingPathComponent("Receiver.app", isDirectory: true)
    try FileManager.default.createDirectory(at: receiver, withIntermediateDirectories: true)
    ExternalFileOpen.remember(receiver, for: addressedFile, defaults: defaults)
    let another = fixture.appendingPathComponent("README.MD")
    try check(ExternalFileOpen.preferred(for: another, defaults: UserDefaults(suiteName: suite)!) == receiver,
              "remember app across files and preference instances")
    try check(ExternalFileOpen.preferred(for: fixture.appendingPathComponent("test.html"), defaults: defaults) == nil,
              "different extensions have separate preferences")
    let slow = ExternalFileOpen.beginChoice(receiver, for: addressedFile, defaults: defaults)
    let otherApp = fixture.appendingPathComponent("Other.app", isDirectory: true)
    try FileManager.default.createDirectory(at: otherApp, withIntermediateDirectories: true)
    let latest = ExternalFileOpen.beginChoice(otherApp, for: another, defaults: defaults)
    let html = fixture.appendingPathComponent("test.html")
    let unrelated = ExternalFileOpen.beginChoice(receiver, for: html, defaults: defaults)
    latest()
    slow()
    try check(ExternalFileOpen.preferred(for: addressedFile, defaults: defaults) == otherApp,
              "a slower app launch cannot undo a later choice for the same extension")
    let delayed = ExternalFileOpen.beginChoice(receiver, for: addressedFile, defaults: defaults)
    ExternalFileOpen.remember(nil, for: another, defaults: defaults)
    delayed()
    unrelated()
    try check(ExternalFileOpen.preferred(for: addressedFile, defaults: defaults) == nil,
              "restoring the system default invalidates pending choices")
    try check(ExternalFileOpen.preferred(for: html, defaults: defaults) == receiver,
              "choices for other extensions remain independent")
    ExternalFileOpen.remember(receiver, for: addressedFile, defaults: defaults)
    try FileManager.default.removeItem(at: receiver)
    try check(ExternalFileOpen.preferred(for: addressedFile, defaults: defaults) == nil, "missing application falls back")
    let codeAddress = ExternalFileOpen.address(file: addressedFile, line: 14, bundleID: "com.microsoft.VSCode")
    try check(codeAddress.scheme == "vscode" && codeAddress.host == "file" && codeAddress.fragment == nil
              && URLComponents(url: codeAddress, resolvingAgainstBaseURL: false)?.path == addressedFile.path + ":14:1",
              "VS Code deep link preserves the path and line through URL encoding")
    let insidersAddress = ExternalFileOpen.address(file: addressedFile, line: 14, bundleID: "com.microsoft.VSCodeInsiders")
    try check(insidersAddress.scheme == "vscode-insiders", "Insiders uses its own URL scheme")
    try check(ExternalFileOpen.address(file: addressedFile, line: 14, bundleID: "dev.nomoo.receiver") == addressedFile,
              "an editor without line addressing receives the original file URL")
    try check(ExternalFileOpen.address(file: addressedFile, line: nil, bundleID: "com.microsoft.VSCode") == addressedFile,
              "opening without a line uses the original file URL")

    let markdown = FileMarkdown.render("""
    # Report

    **Summary** and *notes*.

    ~~~sh
    echo hi
    ~~~

    | File | Status |
    | --- | --- |
    | test.md | Ready |
    """, relativeTo: url)
    try check(markdown.string.contains("File\tStatus\ntest.md\tReady"), "readable table layout")
    try check(markdown.string.contains("echo hi"), "code preserved")
    try check(markdown.string.contains("Report\nSummary and notes."), "block and inline structure")
    print("PASS: encoding, newline round-trip, permissions, conflicts, no-overwrite draft recovery, symbolic links, size/binary guards, file references, editor addressing, Markdown blocks and tables")
}

@main
struct FileToolsSmoke {
    @MainActor
    static func main() throws { try run() }
}
