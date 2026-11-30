import Foundation

/// The opening line of a fenced block of code.
struct Fence {
    let character: Character
    let count: Int
    let indent: Int
    let info: String

    init?(_ line: Substring) {
        indent = line.indentWidth
        guard indent <= 3 else { return nil }
        let rest = line.drop { $0 == " " }
        guard let first = rest.first, first == "`" || first == "~" else { return nil }
        count = rest.prefix { $0 == first }.count
        guard count >= 3 else { return nil }
        info = rest.dropFirst(count).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        character = first
    }

    /// Whether a line being written may still become the closing fence.
    func mayClose(_ line: Substring) -> Bool {
        guard line.indentWidth <= 3 else { return false }
        let rest = line.drop { $0 == " " }
        return rest.count < count && rest.allSatisfy { $0 == character }
    }

    func isClosed(by line: Substring) -> Bool {
        guard line.indentWidth <= 3 else { return false }
        let rest = line.drop { $0 == " " }
        let run = rest.prefix { $0 == character }.count
        return run >= count && rest.dropFirst(run).allSatisfy(\.isWhitespace)
    }
}

/// A heading written with hashes.
struct Heading {
    let level: Int
    let text: String

    init?(_ line: Substring) {
        guard line.indentWidth <= 3 else { return nil }
        let rest = line.drop { $0 == " " }
        let hashes = rest.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let after = rest.dropFirst(hashes)
        guard after.first.map({ $0 == " " || $0 == "\t" }) ?? true else { return nil }
        var text = after.trimmingCharacters(in: .whitespaces)
        let closing = text.reversed().prefix { $0 == "#" }.count
        if closing > 0, closing == text.count || text.dropLast(closing).last == " " {
            text = String(text.dropLast(closing)).trimmingCharacters(in: .whitespaces)
        }
        level = hashes
        self.text = text
    }
}

/// The marker of an item of a list.
struct ListMarker {
    let indent: Int
    /// The number of a numbered item, nil for a bullet.
    let number: Int?
    /// The bullet, or the dot or parenthesis after the number: a list keeps the same one.
    let delimiter: Character
    /// The column its content starts at, which its other lines are indented to.
    let contentIndent: Int
    let content: Substring

    init?(_ line: Substring) {
        indent = line.indentWidth
        let rest = line.strippingIndent(indent)
        guard let first = rest.first else { return nil }
        var width = 1
        if "-*+".contains(first) {
            number = nil
            delimiter = first
        } else {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count), let mark = rest.dropFirst(digits.count).first,
                mark == "." || mark == ")"
            else { return nil }
            number = Int(digits)
            delimiter = mark
            width = digits.count + 1
        }
        let after = rest.dropFirst(width)
        if after.isEmpty {
            contentIndent = indent + width + 1
            content = after
            return
        }
        guard after.first == " " || after.first == "\t" else { return nil }
        var spaces = after.prefix { $0 == " " }.count
        if spaces > 4 || spaces == 0 { spaces = 1 }
        contentIndent = indent + width + spaces
        content = after.dropFirst(spaces)
    }
}

/// The cells of the rows of a table.
enum Table {
    /// The texts of the cells of a row, split on the pipes that are not escaped.
    static func cells(_ line: Substring) -> [String] {
        var row = Substring(line.trimmingCharacters(in: .whitespaces))
        if row.first == "|" { row = row.dropFirst() }
        if row.last == "|", !row.dropLast().hasSuffix("\\") { row = row.dropLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in row {
            if character == "|", !escaped {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
            escaped = character == "\\" && !escaped
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    /// The alignments a delimiter row sets, nil if the line is not one.
    static func delimiter(_ line: Substring) -> [MarkdownAlignment]? {
        guard line.contains("|"), line.contains("-") else { return nil }
        var alignments: [MarkdownAlignment] = []
        for cell in cells(line) {
            let dashes = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }), cell.count - dashes.count <= 2 else { return nil }
            alignments.append(alignment(of: cell))
        }
        return alignments
    }

    /// The alignments of a delimiter row still being written: its cells so far.
    static func partialDelimiter(_ line: Substring) -> [MarkdownAlignment]? {
        let row = line.trimmingCharacters(in: .whitespaces)
        if row.isEmpty { return [] }
        guard let first = row.first, "|:-".contains(first), row.allSatisfy({ "|:- \t".contains($0) }) else {
            return nil
        }
        return cells(line[...]).map(alignment(of:))
    }

    private static func alignment(of cell: String) -> MarkdownAlignment {
        let left = cell.hasPrefix(":")
        let right = cell.count > 1 && cell.hasSuffix(":")
        return switch (left, right) {
        case (true, true): .center
        case (false, true): .trailing
        default: .leading
        }
    }
}

/// The tests a block parser runs on a line.
extension Substring {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }

    /// The width of the indent, a tab reaching the next multiple of four.
    var indentWidth: Int {
        var width = 0
        for character in self {
            if character == " " {
                width += 1
            } else if character == "\t" {
                width = (width / 4 + 1) * 4
            } else {
                break
            }
        }
        return width
    }

    /// The line without the given width of indent.
    func strippingIndent(_ columns: Int) -> Substring {
        var width = 0
        var index = startIndex
        while index < endIndex, width < columns {
            if self[index] == " " {
                width += 1
            } else if self[index] == "\t" {
                width = (width / 4 + 1) * 4
            } else {
                break
            }
            index = self.index(after: index)
        }
        return self[index...]
    }

    /// A line of three or more dashes, stars or underscores, spaces between them allowed.
    var isRule: Bool {
        guard indentWidth <= 3 else { return false }
        let marks = filter { $0 != " " && $0 != "\t" }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    /// The level of the heading this line underlines: 1 under equal signs, 2 under dashes.
    var setextLevel: Int? {
        guard indentWidth <= 3 else { return nil }
        let marks = trimmingCharacters(in: .whitespaces)
        guard let first = marks.first, first == "=" || first == "-", marks.allSatisfy({ $0 == first }) else {
            return nil
        }
        if first == "-", marks.count < 3 { return nil }
        return first == "=" ? 1 : 2
    }

    /// The content of a line of a quote, nil if the line is not one.
    var quoted: Substring? {
        guard indentWidth <= 3 else { return nil }
        let rest = drop { $0 == " " }
        guard rest.first == ">" else { return nil }
        let content = rest.dropFirst()
        return content.first == " " ? content.dropFirst() : content
    }
}
