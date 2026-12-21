import Foundation

/// All positions, including selection after a replacement, are TextKit UTF-16 offsets.
enum NoteLists {
    enum Command { case enter, indent, outdent, backspace }
    struct Edit {
        let range: NSRange
        let text: String
        let selection: NSRange
    }

    static let prefix = try! NSRegularExpression(
        pattern: #"^([ \t]*)(?:(#{1,6})|([-*+])(?:[ \t]+\[([ xX])\])?|([0-9]{1,9}[.)])|(>))[ \t]+"#)

    /// Markdown fences can be indented, use either delimiter, and contain shorter runs.
    struct Fence {
        private var token: Character?
        private var count = 0
        var open: Bool { token != nil }

        mutating func consume(_ line: String) -> Bool {
            let body = line.drop(while: { $0 == " " || $0 == "\t" })
            guard let first = body.first, first == "`" || first == "~" else { return false }
            let n = body.prefix(while: { $0 == first }).count
            guard n >= 3 else { return false }
            if let token {
                guard token == first, n >= count, body.dropFirst(n).allSatisfy(\.isWhitespace) else { return false }
                self.token = nil
            } else {
                token = first
                count = n
            }
            return true
        }
    }

    static func edit(_ text: String, selection: NSRange, command: Command) -> Edit? {
        let raw = text as NSString
        guard selection.location <= raw.length, selection.length <= raw.length - selection.location else { return nil }
        var start = 0, end = 0, contentEnd = 0
        raw.getLineStart(&start, end: &end, contentsEnd: &contentEnd,
                         for: NSRange(location: selection.location, length: 0))
        let line = NSRange(location: start, length: contentEnd - start)
        guard NSMaxRange(selection) <= contentEnd,
              let match = prefix.firstMatch(in: text, options: .anchored, range: line),
              match.range(at: 2).length == 0 else { return nil }
        var fence = Fence()
        raw.enumerateSubstrings(in: NSRange(location: 0, length: start), options: .byLines) { line, _, _, _ in
            if let line { _ = fence.consume(line) }
        }
        guard !fence.open else { return nil }
        let indent = raw.substring(with: match.range(at: 1))
        let body = NSMaxRange(match.range)
        let token = NSRange(location: NSMaxRange(match.range(at: 1)), length: body - NSMaxRange(match.range(at: 1)))
        func replacement(_ range: NSRange, _ value: String, caret: NSRange? = nil) -> Edit {
            Edit(range: range, text: value, selection: caret ?? NSRange(location: range.location + value.utf16.count, length: 0))
        }

        switch command {
        case .indent:
            return replacement(NSRange(location: start, length: 0), "  ",
                               caret: NSRange(location: selection.location + 2, length: selection.length))
        case .outdent:
            let n = indent.hasPrefix("  ") ? 2 : min(1, indent.utf16.count)
            guard n > 0 else { return nil }
            let from = max(start, selection.location - n)
            return replacement(NSRange(location: start, length: n), "",
                               caret: NSRange(location: from, length: max(0, NSMaxRange(selection) - n - from)))
        case .backspace:
            guard selection.location == body, selection.length == 0 else { return nil }
            return replacement(token, "")
        case .enter:
            guard selection.location >= body else { return nil }
            if selection.length == 0, raw.substring(with: NSRange(location: body, length: contentEnd-body))
                .trimmingCharacters(in: .whitespaces).isEmpty {
                return replacement(line, "")
            }
            let number = match.range(at: 5)
            if number.length > 0 {
                let digits = raw.substring(with: number)
                guard let n = Int(digits.dropLast()), n < 999_999_999 else { return nil }
                let suffix = String(digits.suffix(1))
                let value = "\n" + indent + String(n + 1) + suffix + " "
                // Change only a contiguous, already consecutive run. Keep deliberate resets.
                var expected = n + 1
                var cursor = end
                let tail = NSMutableString()
                var copied = NSMaxRange(selection)
                while cursor < raw.length && expected < 999_999_999 {
                    let range = raw.lineRange(for: NSRange(location: cursor, length: 0))
                    guard let next = prefix.firstMatch(in: text, options: .anchored, range: range),
                          next.range(at: 5).length > 0,
                          raw.substring(with: next.range(at: 1)) == indent,
                          raw.substring(with: next.range(at: 5)) == String(expected) + suffix else { break }
                    let num = next.range(at: 5)
                    tail.append(raw.substring(with: NSRange(location: copied, length: num.location - copied)))
                    tail.append(String(expected + 1) + suffix)
                    copied = NSMaxRange(num)
                    expected += 1
                    cursor = NSMaxRange(range)
                }
                return replacement(NSRange(location: selection.location, length: copied - selection.location),
                                   value + (tail as String), caret: NSRange(location: selection.location + value.utf16.count, length: 0))
            }
            let marker = match.range(at: 3).length > 0 ? raw.substring(with: match.range(at: 3)) : ">"
            return replacement(selection, "\n" + indent + marker + (match.range(at: 4).length > 0 ? " [ ] " : " "))
        }
    }
}
