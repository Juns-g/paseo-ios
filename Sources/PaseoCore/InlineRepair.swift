import Foundation

/// Fixes over cmark's inline output, applied to one finished row's runs.
///
/// - **CJK bold.** CommonMark's flanking rules don't let `**` close after CJK punctuation when a
///   character follows (`**重要。**的` stays literal), nor open before CJK punctuation after a letter.
///   Literal `**` pairs left in plain runs, where a delimiter touches CJK text or punctuation, become bold.
/// - **Inline math.** `$…$` (pandoc's rule: no space inside either `$`, the closing one not followed by a
///   digit, so `$5 and $10` stays text) shows as monospaced source; there is no math renderer.
public enum InlineRepair {
    public static func apply(_ runs: [TranscriptRun]) -> [TranscriptRun] {
        inlineMath(cjkBold(runs))
    }

    // MARK: CJK bold

    static func cjkBold(_ runs: [TranscriptRun]) -> [TranscriptRun] {
        // Characters of the plain (non-code, non-bold-already) runs with their run index.
        var chars: [(Character, Int)] = []
        for (index, run) in runs.enumerated() { for c in run.text { chars.append((c, index)) } }
        guard chars.count >= 5 else { return runs }
        // Delimiter positions: "**" in a run that is neither code nor already bold.
        var delimiters: [Int] = []
        var i = 0
        while i + 1 < chars.count {
            let run = runs[chars[i].1]
            if chars[i].0 == "*", chars[i + 1].0 == "*", chars[i].1 == chars[i + 1].1, !run.code, !run.bold,
               (i + 2 >= chars.count || chars[i + 2].0 != "*"), (i == 0 || chars[i - 1].0 != "*") {
                delimiters.append(i)
                i += 2
            } else {
                i += 1
            }
        }
        guard delimiters.count >= 2 else { return runs }
        var bold = Array(repeating: false, count: chars.count)
        var removed = Set<Int>()
        var k = 0
        while k + 1 < delimiters.count {
            let open = delimiters[k], close = delimiters[k + 1]
            let inner = (open + 2)..<close
            let before = open > 0 ? chars[open - 1].0 : nil
            let after = close + 2 < chars.count ? chars[close + 2].0 : nil
            let first = inner.isEmpty ? nil : chars[inner.lowerBound].0
            let last = inner.isEmpty ? nil : chars[inner.upperBound - 1].0
            let touchesCJK = [before, first, last, after].contains { $0.map(isCJK) == true }
            if !inner.isEmpty, first?.isWhitespace == false, last?.isWhitespace == false, touchesCJK {
                for index in inner { bold[index] = true }
                removed.formUnion([open, open + 1, close, close + 1])
                k += 2
            } else {
                k += 1
            }
        }
        guard !removed.isEmpty else { return runs }
        var result: [TranscriptRun] = []
        for (index, (char, runIndex)) in chars.enumerated() where !removed.contains(index) {
            var style = runs[runIndex]
            if bold[index] { style.bold = true }
            style.text = String(char)
            if var last = result.last, last.sameStyle(as: style) {
                last.text.append(char)
                result[result.count - 1] = last
            } else {
                result.append(style)
            }
        }
        return result
    }

    /// Han, kana, hangul and the CJK / full-width punctuation blocks.
    static func isCJK(_ c: Character) -> Bool {
        guard let scalar = c.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF,
             0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    // MARK: Inline math

    static func inlineMath(_ runs: [TranscriptRun]) -> [TranscriptRun] {
        guard runs.contains(where: { !$0.code && $0.text.contains("$") }) else { return runs }
        var result: [TranscriptRun] = []
        for run in runs {
            guard !run.code, run.link == nil, run.text.contains("$") else {
                result.append(run)
                continue
            }
            let chars = Array(run.text)
            var plain = ""
            var i = 0
            func flushPlain() {
                guard !plain.isEmpty else { return }
                var piece = run
                piece.text = plain
                result.append(piece)
                plain = ""
            }
            while i < chars.count {
                if chars[i] == "$", !(i > 0 && chars[i - 1] == "\\"), i + 1 < chars.count, chars[i + 1] != "$",
                   !chars[i + 1].isWhitespace, let close = closing(chars, from: i + 1) {
                    flushPlain()
                    var math = run
                    math.code = true
                    math.bold = false
                    math.italic = false
                    math.text = String(chars[(i + 1)..<close])
                    result.append(math)
                    i = close + 1
                } else {
                    plain.append(chars[i])
                    i += 1
                }
            }
            flushPlain()
        }
        return result
    }

    private static func closing(_ chars: [Character], from start: Int) -> Int? {
        var j = start
        while j < chars.count {
            if chars[j] == "$" {
                guard !chars[j - 1].isWhitespace, chars[j - 1] != "\\" else { return nil }
                if j + 1 < chars.count, chars[j + 1].isNumber { return nil }
                return j
            }
            if chars[j] == "\n" { return nil }
            j += 1
        }
        return nil
    }

    /// `$$ … $$` as a whole paragraph: its formula source, else nil.
    public static func displayMath(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 4, trimmed.hasPrefix("$$"), trimmed.hasSuffix("$$") else { return nil }
        let inner = trimmed.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inner.isEmpty, !inner.contains("$$") else { return nil }
        return inner
    }
}
