import Foundation

/// Finds script boundaries in a Legado rule. Indices always refer to the
/// original text. No rewriting, evaluation or parser state is shared.
enum LegadoScriptScanner {
    typealias Span = (range: Range<String.Index>, body: Range<String.Index>)

    static func templates(in text: String) -> [Span] {
        var spans: [Span] = []
        var cursor = text.startIndex
        while let open = text.range(of: "{{", range: cursor..<text.endIndex),
              let span = template(in: text, openingAt: open.lowerBound) {
            spans.append(span)
            cursor = span.range.upperBound
        }
        return spans
    }

    static func template(in text: String, openingAt start: String.Index) -> Span? {
        let body = text.index(start, offsetBy: 2)
        let first = text[body...].drop(while: \.isWhitespace)
        // A rule inside a field template may start with an XPath descendant
        // axis. Its slashes must not consume the terminator as a JS comment.
        let selector = first.hasPrefix("//") || first.hasPrefix("$.") || first.hasPrefix("$[")
            || (first.hasPrefix("@") && first.prefix(4).lowercased() != "@js:")
        guard let end = boundary(.template, in: text, from: body, selector: selector) else { return nil }
        return (start..<text.index(end, offsetBy: 2), body..<end)
    }

    /// Only top-level tags start a script. CSS attributes, request options
    /// and inline expressions can contain marker text of their own.
    static func nextScript(in text: String, from start: String.Index) -> Span? {
        var quote: Character?
        var depth = 0
        var cursor = start
        while cursor < text.endIndex {
            let i = cursor
            let c = text[i]
            text.formIndex(after: &cursor)
            if let current = quote {
                if c == "\\" && cursor < text.endIndex {
                    text.formIndex(after: &cursor)
                } else if c == current {
                    quote = nil
                }
            } else if c == "'" || c == "\"" || c == "`" {
                quote = c
            } else if depth == 0 && (c == "<" || c == "@") {
                let tag = text[i...].prefix(4).lowercased()
                if tag == "@js:" {
                    return (i..<text.endIndex, text.index(i, offsetBy: 4)..<text.endIndex)
                }
                if tag == "<js>" {
                    let body = text.index(i, offsetBy: 4)
                    guard let close = boundary(.tag, in: text, from: body) else { return nil }
                    return (i..<text.index(close, offsetBy: 5), body..<close)
                }
            } else if c == "{", text[cursor...].first == "{" {
                guard let span = template(in: text, openingAt: i) else { return nil }
                cursor = span.range.upperBound
            } else if c == "{" || c == "(" || c == "[" {
                depth += 1
            } else if c == "}" || c == ")" || c == "]" {
                depth = max(0, depth - 1)
            }
        }
        return nil
    }

    enum Boundary {
        case tag, template, replacement, put
    }

    /// Scan just enough JS lexical structure to protect delimiter-like
    /// text. Track nested template literals iteratively, even in long rules.
    static func boundary(_ marker: Boundary, in text: String, from start: String.Index,
                         selector: Bool = false) -> String.Index? {
        var cursor = start
        var depth = 0
        var quote: Character?
        var interpolations: [Int] = []
        var allowsRegex = true
        var inClass = false
        while cursor < text.endIndex {
            let i = cursor
            let c = text[i]
            text.formIndex(after: &cursor)
            if let current = quote {
                if c == "\\" {
                    if cursor < text.endIndex { text.formIndex(after: &cursor) }
                } else if current == "`", c == "$", text[cursor...].first == "{" {
                    interpolations.append(depth)
                    depth += 1
                    text.formIndex(after: &cursor)
                    quote = nil
                    allowsRegex = true
                } else if current == "/" && c == "[" {
                    inClass = true
                } else if current == "/" && c == "]" {
                    inClass = false
                } else if c == current && !inClass {
                    quote = nil
                    allowsRegex = false
                }
                continue
            }

            if interpolations.isEmpty {
                switch marker {
                case .tag where c == "<" && text[i...].prefix(5).lowercased() == "</js>",
                     .template where c == "}" && depth == 0 && text[cursor...].first == "}",
                     .replacement where c == "#" && text[cursor...].first == "#",
                     .put where c == "@" && text[i...].prefix(6).lowercased() == "@put:{":
                    return i
                default: break
                }
            }
            if c.isWhitespace { continue }
            if c == "'" || c == "\"" || c == "`" {
                quote = c
            } else if c == "{" {
                depth += 1
                allowsRegex = true
            } else if c == "}" {
                depth = max(0, depth - 1)
                if interpolations.last == depth {
                    interpolations.removeLast()
                    quote = "`"
                }
                allowsRegex = false
            } else if selector {
                continue
            } else if c == "/" {
                switch text[cursor...].first {
                case "/":
                    // Some legacy blocks omit the newline between a trailing
                    // line comment and the closing tag. Only use this fallback
                    // if there is no following line of executable script.
                    if let newline = text[cursor...].firstIndex(where: \.isNewline) {
                        cursor = newline
                    } else if marker == .tag {
                        return text.range(of: "</js>", options: [.caseInsensitive, .backwards],
                                          range: cursor..<text.endIndex)?.lowerBound
                    } else {
                        return nil
                    }
                case "*":
                    text.formIndex(after: &cursor)
                    guard let end = text.range(of: "*/", range: cursor..<text.endIndex) else { return nil }
                    cursor = end.upperBound
                default:
                    // After an operand this is division, including "a / b".
                    if allowsRegex { quote = "/" }
                    allowsRegex = true
                }
            } else if c.isLetter || c == "_" || c == "$" {
                while cursor < text.endIndex {
                    let next = text[cursor]
                    guard next.isLetter || next.isNumber || next == "_" || next == "$" else { break }
                    text.formIndex(after: &cursor)
                }
                switch text[i..<cursor] {
                case "return", "throw", "case", "typeof", "void", "delete", "in", "of", "yield", "await":
                    allowsRegex = true
                default: allowsRegex = false
                }
            } else if (c == "+" || c == "-") && text[cursor...].first == c {
                text.formIndex(after: &cursor)
            } else {
                allowsRegex = !c.isNumber && c != ")" && c != "]" && c != "."
            }
        }
        return nil
    }
}
