import Foundation

/// Shortens text used as a title: the first line only, and bare URLs as host + path.
public enum TitleText {
    /// "https://github.com/cv-cat/" → "github.com/cv-cat"; other text keeps its first line.
    public static func compact(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.contains(" "), let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", var host = url.host() else { return trimmed }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path()
        while path.hasSuffix("/") { path.removeLast() }
        return host + path
    }

    /// Splits a leading emoji ("💳 账单导出核对") off a title. Titles that don't start with an emoji
    /// come back whole.
    public static func leadingEmoji(_ title: String) -> (emoji: String?, text: String) {
        guard let first = title.first, isEmoji(first) else { return (nil, title) }
        let rest = title.dropFirst().drop { $0 == " " || $0 == "\u{3000}" }
        return rest.isEmpty ? (nil, title) : (String(first), String(rest))
    }

    /// The title as a list row shows it: a leading emoji followed by exactly one space
    /// ("🤖客户端测试" → "🤖 客户端测试"), so emoji titles read alike.
    public static func inlineEmoji(_ title: String) -> String {
        let parts = leadingEmoji(title)
        return parts.emoji.map { "\($0) \(parts.text)" } ?? title
    }

    private static func isEmoji(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        // Pictographs draw as emoji by default; text-style symbols (©, digits) only with a selector.
        return scalar.properties.isEmojiPresentation
            || (scalar.properties.isEmoji && character.unicodeScalars.count > 1 && !scalar.properties.isASCIIHexDigit && scalar.value > 0x7F)
    }
}
