import AppKit

@MainActor
enum FileMarkdown {
    private struct Run {
        let text: String
        let components: [PresentationIntent.IntentType]
        let inline: InlinePresentationIntent
        let link: URL?
    }

    private struct TableRow {
        let id: Int
        var cells: [Int: NSMutableAttributedString] = [:]
    }

    static func render(_ source: String, relativeTo url: URL, style: ContentStyle = ContentStyle()) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: source, options: options, baseURL: url.deletingLastPathComponent()) else {
            return NSAttributedString(string: source, attributes: [.font: NSFont.systemFont(ofSize: 14)])
        }
        let runs = parsed.runs.map { run in
            Run(text: String(parsed[run.range].characters), components: run.presentationIntent?.components ?? [],
                inline: run.inlinePresentationIntent ?? [], link: run.link)
        }

        let output = NSMutableAttributedString()
        var index = 0
        while index < runs.count {
            let run = runs[index]
            let next: Int
            if let table = tableID(run) {
                next = runs[index...].firstIndex { tableID($0) != table } ?? runs.count
                output.append(renderTable(runs[index..<next]))
            } else {
                let block = run.components.first?.identity
                next = runs[(index + 1)...].firstIndex { $0.components.first?.identity != block } ?? runs.count
                output.append(renderBlock(runs[index..<next]))
            }

            if next < runs.count { output.append(NSAttributedString(string: "\n")) }
            index = next
        }
        if style.family != "" || style.size > 0 || style.thick || !style.ligatures || style.height > 0 {
            let range = NSRange(location: 0, length: output.length)
            output.enumerateAttributes(in: range) { attrs, span, _ in
                guard var font = attrs[.font] as? NSFont else { return }
                let manager = NSFontManager.shared
                if !style.family.isEmpty { font = manager.convert(font, toFamily: style.family) }
                if style.size > 0 { font = manager.convert(font, toSize: font.pointSize * CGFloat(style.size) / 14) }
                if style.thick { font = manager.convertWeight(true, of: font) }
                output.addAttribute(.font, value: font, range: span)
                if !style.ligatures { output.addAttribute(.ligature, value: 0, range: span) }
                if style.height > 0 {
                    let paragraph = (attrs[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                    paragraph.lineHeightMultiple = 1 + CGFloat(style.height) / 100
                    output.addAttribute(.paragraphStyle, value: paragraph, range: span)
                }
            }
        }
        return output
    }

    private static func tableID(_ run: Run) -> Int? {
        run.components.first {
            if case .table = $0.kind { return true }
            return false
        }?.identity
    }

    private static func renderBlock(_ runs: ArraySlice<Run>) -> NSAttributedString {
        guard let first = runs.first else { return NSAttributedString() }
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 8
        var base = NSFont.systemFont(ofSize: 14)
        var prefix = ""
        var color = NSColor.labelColor
        var isCode = false
        switch first.components.first?.kind {
        case .header(let level):
            base = .systemFont(ofSize: CGFloat(max(16, 24 - level * 2)), weight: .semibold)
            paragraph.paragraphSpacingBefore = 5
        case .codeBlock:
            base = .monospacedSystemFont(ofSize: 13, weight: .regular)
            paragraph.firstLineHeadIndent = 12
            paragraph.headIndent = 12
            paragraph.paragraphSpacing = 2
            isCode = true
        case .thematicBreak:
            prefix = "────────"
        default:
            break
        }

        let quoteDepth = first.components.filter { $0.kind == .blockQuote }.count
        if quoteDepth > 0 {
            paragraph.firstLineHeadIndent += CGFloat(quoteDepth) * 14
            paragraph.headIndent += CGFloat(quoteDepth) * 14
            color = .secondaryLabelColor
            prefix += "› "
        }

        var listDepth = 0
        for (index, component) in first.components.enumerated() {
            guard case .listItem(let ordinal) = component.kind else { continue }
            listDepth += 1
            if listDepth == 1 {
                let owner = first.components.dropFirst(index + 1).first?.kind
                prefix += owner == .orderedList ? "\(ordinal). " : "• "
            }
        }
        if listDepth > 0 {
            paragraph.firstLineHeadIndent += CGFloat(listDepth - 1) * 18
            paragraph.headIndent = paragraph.firstLineHeadIndent + 18
        }

        let output = NSMutableAttributedString(string: prefix)
        for run in runs {
            output.append(styled(run, base: base, color: color))
        }
        let range = NSRange(location: 0, length: output.length)
        output.addAttribute(.paragraphStyle, value: paragraph, range: range)
        if isCode { output.addAttribute(.backgroundColor, value: NSColor.quaternaryLabelColor.withAlphaComponent(0.06), range: range) }
        return output
    }

    private static func renderTable(_ runs: ArraySlice<Run>) -> NSAttributedString {
        var rows: [TableRow] = []
        var columnCount = 0
        for run in runs {
            guard let cell = run.components.first,
                  case .tableCell(let column) = cell.kind,
                  let row = run.components.dropFirst().first else { continue }
            if rows.last?.id != row.identity { rows.append(TableRow(id: row.identity)) }
            let base = NSFont.monospacedSystemFont(ofSize: 12, weight: row.kind == .tableHeaderRow ? .semibold : .regular)
            let rowIndex = rows.count - 1
            let cellText = rows[rowIndex].cells[column, default: NSMutableAttributedString()]
            cellText.append(styled(run, base: base, color: .labelColor))
            rows[rowIndex].cells[column] = cellText
            columnCount = max(columnCount, column + 1)
        }

        var widths = [CGFloat](repeating: 28, count: columnCount)
        for row in rows {
            for (column, cell) in row.cells {
                widths[column] = max(widths[column], ceil(cell.size().width) + 20)
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 3
        var nextColumn: CGFloat = 0
        paragraph.tabStops = widths.map { width in
            nextColumn += width
            return NSTextTab(textAlignment: .left, location: nextColumn, options: [:])
        }

        let output = NSMutableAttributedString()
        for row in rows {
            if output.length > 0 { output.append(NSAttributedString(string: "\n")) }
            for column in 0..<columnCount {
                if column > 0 { output.append(NSAttributedString(string: "\t")) }
                if let value = row.cells[column] { output.append(value) }
            }
        }
        output.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: output.length))
        return output
    }

    private static func styled(_ run: Run, base: NSFont, color: NSColor) -> NSAttributedString {
        var font = run.inline.contains(.code) ? NSFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular) : base
        if run.inline.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if run.inline.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if run.inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link = run.link, ["https", "http", "file"].contains(link.scheme?.lowercased()) {
            attributes[.link] = link
        }
        return NSAttributedString(string: run.text, attributes: attributes)
    }
}
