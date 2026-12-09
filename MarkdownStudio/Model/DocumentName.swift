import Foundation

/// File names for new documents: a timestamp at first, then the title.
/// iOS creates every new document as "Untitled", which says nothing in the Files app.
nonisolated enum DocumentName {
    /// Heading, list, task and quote markers at the start of a line.
    private static let linePrefix = try! NSRegularExpression(pattern: "^\\s*(?:(?:#{1,6}|[-*+>]|\\d+[.)])\\s+)+(?:\\[[ xX]\\]\\s+)?")

    /// The name the system gives new documents ("Untitled", "Untitled 2", …).
    static func isUntitled(_ name: String) -> Bool {
        name.range(of: "^untitled(?: \\d+)?$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A name from `timestamped`, possibly made unique ("… 2").
    static func isTimestamp(_ name: String) -> Bool {
        name.range(of: "^\\d{4}-\\d{2}-\\d{2} \\d{2}-\\d{2}(?:-\\d{2})?(?: \\d+)?$", options: .regularExpression) != nil
    }

    /// The first heading, the front matter's `title:` or else the first line
    /// of text, as a file name (without extension). Nil when there's nothing to go on.
    static func suggested(from text: String) -> String? {
        // Outline titles are already plain text ("Untitled" for empty headings, which is skipped).
        if let name = OutlineParser.parse(text).lazy.compactMap({ fileName($0.title) }).first {
            return name
        }
        var body = text
        if let range = MarkdownHighlighter.frontMatterRange(in: text) {
            let frontMatter = (text as NSString).substring(with: range)
            if let match = frontMatter.range(of: "(?m)^title:[ \\t]*(.+)$", options: .regularExpression) {
                let title = frontMatter[match].dropFirst("title:".count)
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
                if let name = fileName(title) { return name }
            }
            body = (text as NSString).substring(from: NSMaxRange(range))
        }
        for line in body.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Fences, rules and comments aren't titles.
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") || trimmed.hasPrefix("<!--")
                || trimmed.range(of: "^([-*_])(\\s*\\1){2,}$", options: .regularExpression) != nil {
                continue
            }
            let text = linePrefix.stringByReplacingMatches(in: trimmed, range: NSRange(location: 0, length: trimmed.utf16Length),
                                                           withTemplate: "")
            if let name = fileName(OutlineParser.strip(text)) { return name }
        }
        return nil
    }

    /// The name of a document whose text suggests none (yet).
    static func timestamped(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // No dots: the title bar would take ".09" for an extension and hide it.
        // Seconds, so a new document doesn't take the name of one renamed
        // moments ago (the document browser fails to create it there).
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return formatter.string(from: date)
    }

    /// `title` made safe for a file name and cut to a readable length at a word boundary.
    static func fileName(_ title: String, maxLength: Int = 60) -> String? {
        var s = title.replacingOccurrences(of: "[/\\\\:]", with: "-", options: .regularExpression)
        s = s.replacingOccurrences(of: "[*?\"<>|\\p{Cc}]", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        s = s.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        if s.count > maxLength {
            let cut = s.prefix(maxLength)
            s = String(cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut)
            s = s.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".,;-–—")))
        }
        return s.isEmpty || isUntitled(s) ? nil : s
    }
}
