import Foundation

public enum MarkdownBlock: Equatable, Sendable {
    case prose(String)
    case code(language: String?, text: String)
    case heading(level: Int, text: String)
    case bullet(String)
    case numbered(marker: String, text: String)
    case quote(String)
    case table(header: [String], rows: [[String]])
}

/// Splits assistant output into prose and fenced code blocks. Deliberately small:
/// the UI renders prose with `AttributedString(markdown:)` and code with its own
/// highlighted view, so all this needs to do is find the fences.
/// Bounded memo for the markdown parses. A scrolling transcript asks for the same string
/// dozens of times per second; NSCache evicts under memory pressure by itself.
public final class ParseCache<Value: AnyObject>: @unchecked Sendable {
    private let cache = NSCache<NSString, Box<Value>>()

    public init(limit: Int) {
        cache.countLimit = limit
    }

    public func value(_ key: String) -> Value? {
        cache.object(forKey: key as NSString)?.value
    }

    public func store(_ value: Value, for key: String) {
        cache.setObject(Box(value), forKey: key as NSString)
    }

    final class Box<T>: NSObject {
        let value: T
        init(_ value: T) { self.value = value }
    }
}

public enum MarkdownSplitter {
    /// Splits assistant output into blocks the UI can style: fenced code,
    /// tables, ATX headings, bullet/numbered lists, quotes and plain prose.
    private static let splitCache = ParseCache<NSArray>(limit: 300)

    public static func split(_ text: String) -> [MarkdownBlock] {
        if let cached = splitCache.value(text) as? [MarkdownBlock] { return cached }
        let blocks = splitUncached(text)
        splitCache.store(blocks as NSArray, for: text)
        return blocks
    }

    static func splitUncached(_ text: String) -> [MarkdownBlock] {
        guard !text.isEmpty else { return [] }

        var blocks: [MarkdownBlock] = []
        var prose: [String] = []
        var code: [String] = []
        var tableRows: [String] = []
        var language: String?
        var inCode = false

        func flushProse() {
            let joined = prose.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.prose(joined))
            }
            prose.removeAll()
        }

        func flushCode() {
            blocks.append(.code(language: language, text: code.joined(separator: "\n")))
            code.removeAll()
            language = nil
            inCode = false
        }

        func flushTable() {
            guard !tableRows.isEmpty else { return }
            if let table = parseTable(tableRows) {
                blocks.append(table)
            } else {
                prose.append(contentsOf: tableRows)
            }
            tableRows.removeAll()
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushTable()
                if inCode {
                    flushCode()
                } else {
                    flushProse()
                    let info = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = info.isEmpty ? nil : info.split(separator: " ").first.map(String.init)
                    inCode = true
                }
                continue
            }

            if inCode {
                code.append(line)
                continue
            }

            // A table keeps collecting pipe rows until something else shows up.
            if !tableRows.isEmpty {
                if isTableStart(trimmed) {
                    tableRows.append(trimmed)
                    continue
                }
                flushTable()
            }

            if isTableStart(trimmed) {
                flushProse()
                tableRows = [trimmed]
                continue
            }

            if trimmed.isEmpty {
                flushProse()
                continue
            }

            if let heading = parseHeading(trimmed) {
                flushProse()
                blocks.append(heading)
                continue
            }

            if let bullet = parseBullet(trimmed) {
                flushProse()
                blocks.append(bullet)
                continue
            }

            if let numbered = parseNumbered(trimmed) {
                flushProse()
                blocks.append(numbered)
                continue
            }

            if let quote = parseQuote(trimmed) {
                flushProse()
                blocks.append(quote)
                continue
            }

            prose.append(line)
        }

        flushTable()
        if inCode {
            flushCode()
        } else {
            flushProse()
        }
        return blocks
    }

    static func isTableStart(_ line: String) -> Bool {
        line.hasPrefix("|") && line.filter { $0 == "|" }.count >= 2
    }

    /// Parses `| a | b |` header + `|---|:--:|` separator + rows.
    public static func parseTable(_ lines: [String]) -> MarkdownBlock? {
        guard lines.count >= 2 else { return nil }
        let header = tableCells(lines[0])
        guard !header.isEmpty else { return nil }
        guard isSeparatorRow(lines[1]), tableCells(lines[1]).count == header.count else { return nil }

        var rows: [[String]] = []
        for line in lines.dropFirst(2) {
            let cells = tableCells(line)
            guard !cells.isEmpty else { continue }
            var padded = cells
            if padded.count < header.count {
                padded.append(contentsOf: Array(repeating: "", count: header.count - padded.count))
            } else if padded.count > header.count {
                padded = Array(padded.prefix(header.count))
            }
            rows.append(padded)
        }
        return .table(header: header, rows: rows)
    }

    static func tableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") else { return [] }
        trimmed.removeFirst()
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func isSeparatorRow(_ line: String) -> Bool {
        let cells = tableCells(line)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let stripped = cell.replacingOccurrences(of: " ", with: "")
            guard !stripped.isEmpty else { return false }
            let withoutColons = stripped.replacingOccurrences(of: ":", with: "")
            return !withoutColons.isEmpty && withoutColons.allSatisfy { $0 == "-" }
        }
    }

    static func parseHeading(_ line: String) -> MarkdownBlock? {
        guard line.hasPrefix("#") else { return nil }
        let hashes = line.prefix(while: { $0 == "#" })
        guard hashes.count <= 6 else { return nil }
        let rest = line.dropFirst(hashes.count)
        guard rest.isEmpty || rest.hasPrefix(" ") else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return .heading(level: hashes.count, text: text)
    }

    /// Helper for tests and callers that only care about list items.
    public static func bulletLines(_ text: String) -> [MarkdownBlock] {
        split(text).filter { block in
            switch block {
            case .bullet: return true
            default: return false
            }
        }
    }

    static func parseBullet(_ line: String) -> MarkdownBlock? {
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
            let text = String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return .bullet(text) }
        }
        return nil
    }

    static func parseNumbered(_ line: String) -> MarkdownBlock? {
        let digits = line.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        let text = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return .numbered(marker: String(digits), text: text)
    }

    static func parseQuote(_ line: String) -> MarkdownBlock? {
        guard line.hasPrefix(">") else { return nil }
        let text = line.dropFirst().trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : .quote(text)
    }
}

public enum HighlightKind: Sendable {
    case keyword
    case string
    case comment
    case number
}

public struct HighlightSpan: Sendable, Equatable {
    public let range: NSRange
    public let kind: HighlightKind

    public init(range: NSRange, kind: HighlightKind) {
        self.range = range
        self.kind = kind
    }
}

/// Very small tokenizer: enough colour for code snippets without pulling in a
/// syntax highlighting dependency. Comments and strings win over keywords.
public enum CodeHighlighter {
    struct LanguageRules {
        let keywords: Set<String>
        let lineComment: [String]
        let blockComment: (String, String)?
        let hashIsComment: Bool
    }

    static let rulesByLanguage: [String: LanguageRules] = [
        "swift": LanguageRules(
            keywords: [
                "func", "let", "var", "if", "else", "guard", "return", "struct", "class", "enum", "protocol",
                "extension", "import", "for", "while", "switch", "case", "default", "try", "await", "async",
                "throw", "throws", "init", "public", "private", "internal", "final", "static", "self", "nil",
                "true", "false", "some", "any", "where", "in", "defer", "typealias", "actor",
            ],
            lineComment: ["//"],
            blockComment: ("/*", "*/"),
            hashIsComment: false
        ),
        "typescript": LanguageRules(
            keywords: [
                "const", "let", "var", "function", "return", "if", "else", "for", "while", "import", "from",
                "export", "default", "class", "interface", "type", "extends", "implements", "new", "await",
                "async", "try", "catch", "throw", "switch", "case", "break", "continue", "null", "undefined",
                "true", "false", "this", "typeof", "as", "of", "in",
            ],
            lineComment: ["//"],
            blockComment: ("/*", "*/"),
            hashIsComment: false
        ),
        "python": LanguageRules(
            keywords: [
                "def", "class", "return", "if", "elif", "else", "for", "while", "import", "from", "as", "with",
                "try", "except", "finally", "raise", "lambda", "None", "True", "False", "and", "or", "not",
                "in", "is", "pass", "yield", "async", "await", "global", "nonlocal", "assert", "del",
            ],
            lineComment: ["#"],
            blockComment: nil,
            hashIsComment: false
        ),
        "bash": LanguageRules(
            keywords: [
                "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac",
                "function", "return", "local", "export", "echo", "cd", "set", "trap", "exit",
            ],
            lineComment: ["#"],
            blockComment: nil,
            hashIsComment: false
        ),
        "json": LanguageRules(
            keywords: ["true", "false", "null"],
            lineComment: [],
            blockComment: nil,
            hashIsComment: false
        ),
    ]

    static func rules(for language: String?) -> LanguageRules {
        guard let language else {
            return LanguageRules(keywords: [], lineComment: [], blockComment: nil, hashIsComment: false)
        }
        let key = language.lowercased()
        let aliases = [
            "js": "typescript", "jsx": "typescript", "ts": "typescript", "tsx": "typescript",
            "sh": "bash", "shell": "bash", "zsh": "bash", "py": "python", "swift": "swift",
        ]
        return rulesByLanguage[key] ?? rulesByLanguage[aliases[key] ?? ""] ?? rulesByLanguage["swift"] ?? LanguageRules(
            keywords: [], lineComment: [], blockComment: nil, hashIsComment: false
        )
    }

    static func isIdentStart(_ c: unichar) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
    }

    static func isIdentPart(_ c: unichar) -> Bool {
        isIdentStart(c) || (c >= 48 && c <= 57)
    }

    static func isDigit(_ c: unichar) -> Bool {
        c >= 48 && c <= 57
    }

    private static let spanCache = ParseCache<NSArray>(limit: 120)

    public static func spans(in code: String, language: String?) -> [HighlightSpan] {
        let key = "\(language ?? "-")\u{0}\(code)"
        if let cached = spanCache.value(key) as? [HighlightSpan] { return cached }
        let spans = computeSpans(in: code, language: language)
        spanCache.store(spans as NSArray, for: key)
        return spans
    }

    static func computeSpans(in code: String, language: String?) -> [HighlightSpan] {
        let rules = rules(for: language)
        let text = code as NSString
        var spans: [HighlightSpan] = []
        var index = 0

        // No `substring(from:)` in the loop: that copied the whole remainder of the block at
        // every character, so a 200 KB tool result cost gigabytes of copying per render.
        func matches(_ needle: String) -> Bool {
            index + needle.count <= text.length
                && text.substring(with: NSRange(location: index, length: needle.count)) == needle
        }

        while index < text.length {
            if let marker = rules.lineComment.first(where: { matches($0) }) {
                _ = marker
                let lineEnd = text.range(
                    of: "\n",
                    options: [],
                    range: NSRange(location: index, length: text.length - index)
                )
                let end = lineEnd.location == NSNotFound ? text.length : lineEnd.location
                spans.append(HighlightSpan(range: NSRange(location: index, length: end - index), kind: .comment))
                index = end
                continue
            }

            if let (open, close) = rules.blockComment, matches(open) {
                let searchRange = NSRange(location: index + open.count, length: text.length - index - open.count)
                let endRange = text.range(of: close, options: [], range: searchRange)
                let end = endRange.location == NSNotFound ? text.length : endRange.location + endRange.length
                spans.append(HighlightSpan(range: NSRange(location: index, length: end - index), kind: .comment))
                index = end
                continue
            }

            let character = text.character(at: index)
            if character == 0x22 || character == 0x27 || character == 0x60 {
                var cursor = index + 1
                while cursor < text.length {
                    let current = text.character(at: cursor)
                    if current == 0x5C {
                        cursor += 2
                        continue
                    }
                    if current == character {
                        cursor += 1
                        break
                    }
                    cursor += 1
                }
                let end = min(cursor, text.length)
                spans.append(HighlightSpan(range: NSRange(location: index, length: end - index), kind: .string))
                index = end
                continue
            }

            if isIdentStart(character) {
                var cursor = index
                while cursor < text.length, isIdentPart(text.character(at: cursor)) {
                    cursor += 1
                }
                let word = text.substring(with: NSRange(location: index, length: cursor - index))
                if rules.keywords.contains(word) {
                    spans.append(HighlightSpan(range: NSRange(location: index, length: cursor - index), kind: .keyword))
                }
                index = cursor
                continue
            }

            if isDigit(character) {
                var cursor = index
                while cursor < text.length {
                    let current = text.character(at: cursor)
                    if isDigit(current) || current == 0x2E || current == 0x5F || current == 0x78 || (current >= 97 && current <= 102) {
                        cursor += 1
                    } else {
                        break
                    }
                }
                spans.append(HighlightSpan(range: NSRange(location: index, length: cursor - index), kind: .number))
                index = cursor
                continue
            }

            index += 1
        }

        return spans
    }
}
