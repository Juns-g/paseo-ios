import Foundation
import Testing
@testable import PaseoCore

private func parse(_ text: String) -> [TranscriptRow] {
    var markdown = TranscriptMarkdown()
    markdown.update(id: "m", text: text)
    return markdown.rows
}

private func bold(_ row: TranscriptRow) -> [String] { row.runs.filter(\.bold).map(\.text) }

@Test func cjkBoldClosingAfterPunctuationIsRepaired() {
    // cmark leaves this literal: the closing ** follows "。" and precedes "的".
    let row = parse("这是**最重要的一点。**的确如此")[0]
    #expect(row.plainText == "这是最重要的一点。的确如此")
    #expect(bold(row) == ["最重要的一点。"])
    // Opening before CJK punctuation after a letter.
    let quoted = parse("请看**「配置」**部分")[0]
    #expect(quoted.plainText == "请看「配置」部分")
    #expect(bold(quoted) == ["「配置」"])
}

@Test func ordinaryBoldAndLiteralStarsAreUntouched() {
    let row = parse("普通 **粗体** 和 English **bold** text")[0]
    #expect(bold(row) == ["粗体", "bold"])
    // Not touching CJK: left as written (cmark decided).
    #expect(parse("a ** b ** c")[0].plainText == "a ** b ** c")
    #expect(parse("中 ** 文 ** 字")[0].plainText == "中 ** 文 ** 字")
    // Inside inline code: never.
    let code = parse("`a**中文。**b`")[0].runs
    #expect(code.allSatisfy { $0.code })
}

@Test func inlineMathShowsAsMonospacedSource() {
    let row = parse("面积是 $\\pi r^2$，半径 $r$ 米")[0]
    #expect(row.runs.filter(\.code).map(\.text) == ["\\pi r^2", "r"])
    // Currency stays text.
    let money = parse("价格 $5 和 $10")[0].runs
    #expect(money.allSatisfy { !$0.code })
    let range = parse("from $5,$6 to $7")[0].runs
    #expect(range.allSatisfy { !$0.code })
}

@Test func displayMathBecomesACopyableBlock() {
    let rows = parse("公式：\n\n$$\nE = mc^2\n\\sum_{i=1}^n i\n$$\n\n完")
    let code = rows.filter { $0.kind == .code }
    #expect(code.map(\.plainText) == ["E = mc^2", "\\sum_{i=1}^n i"])
    #expect(code.first?.copyText == "E = mc^2\n\\sum_{i=1}^n i")
    let rest = Array(code.dropFirst())
    #expect(rest.allSatisfy { $0.copyText == nil })
    #expect(rows.last?.plainText == "完")
}

@Test func codeBlocksCarryTheirTextForCopy() {
    let rows = parse("```swift\nlet a = 1\nprint(a)\n```")
    #expect(rows.map(\.kind) == [.code, .code])
    #expect(rows[0].copyText == "let a = 1\nprint(a)")
    #expect(rows[1].copyText == nil)
}

@Test func displayMathNeedsBothFences() {
    #expect(InlineRepair.displayMath("$$x$$") == "x")
    #expect(InlineRepair.displayMath("$$\nx") == nil)
    #expect(InlineRepair.displayMath("$$ $$") == nil)
}
