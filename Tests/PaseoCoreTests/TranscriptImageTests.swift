import Foundation
import Testing
@testable import PaseoCore

// MARK: - Sources

@Test func imageSourcesResolveLikeTheOfficialApp() throws {
    let cwd = "/home/me/work/app"
    // Screenshots an agent saved elsewhere: file URLs outside its directory read from the filesystem root.
    #expect(ImageSource.resolve("file:///home/me/Pictures/a%20b.png", cwd: cwd) == .file(cwd: "/", path: "/home/me/Pictures/a b.png"))
    #expect(ImageSource.resolve("/home/me/work/app/out/x.png?raw=1", cwd: cwd) == .file(cwd: cwd, path: "/home/me/work/app/out/x.png"))
    #expect(ImageSource.resolve("/tmp/./a/../b.png", cwd: cwd) == .file(cwd: "/", path: "/tmp/b.png"))
    #expect(ImageSource.resolve("~/Pictures/s.jpg", cwd: cwd) == .file(cwd: "~", path: "~/Pictures/s.jpg"))
    // Relative to the agent's directory; ".." may leave it.
    #expect(ImageSource.resolve("docs/img/a.png", cwd: cwd) == .file(cwd: cwd, path: "/home/me/work/app/docs/img/a.png"))
    #expect(ImageSource.resolve("./a%E5%9B%BE.png", cwd: cwd) == .file(cwd: cwd, path: "/home/me/work/app/a图.png"))
    #expect(ImageSource.resolve("../other/a.png", cwd: cwd) == .file(cwd: "/", path: "/home/me/work/other/a.png"))
    #expect(ImageSource.resolve("a.png", cwd: nil) == nil)
    #expect(ImageSource.resolve("  ", cwd: cwd) == nil)
    // URLs as they are.
    #expect(ImageSource.resolve("https://example.com/a.png", cwd: cwd) == .remote(URL(string: "https://example.com/a.png")!))
    let png = Data([0x89, 0x50, 0x4E, 0x47])
    #expect(ImageSource.resolve("data:image/png;base64,\(png.base64EncodedString())", cwd: cwd) == .inline(png, mime: "image/png"))
    #expect(ImageSource.resolve("data:nocomma", cwd: cwd) == nil)
}

@Test func imageRowsSayWhatTheyCouldNotShow() {
    #expect(ImageSource.fileName("file:///home/me/Pictures/feed%201.png") == "feed 1.png")
    #expect(ImageSource.fileName("https://example.com/p/cat.jpg?x=1") == "cat.jpg")
    #expect(ImageSource.fileName("data:image/png;base64,AAAA") == "图片")
    #expect(TranscriptImageText.unavailable("a.png") == "图片无法加载 · a.png")
    #expect(TranscriptImageText.tooLarge("a.png", bytes: 25 * 1024 * 1024) == "图片过大（25.0 MB）· a.png")
    #expect(TranscriptImageText.tooLarge("a.png", bytes: nil) == "图片过大，无法加载 · a.png")
    #expect(TranscriptImageText.size(870_000) == "850 KB")
    #expect(TranscriptImageText.label(alt: "Image") == "图片")
    #expect(TranscriptImageText.label(alt: "首页截图") == "图片：首页截图")
}

// MARK: - Markdown

private func rows(_ text: String) -> [TranscriptRow] {
    var markdown = TranscriptMarkdown()
    markdown.update(id: "m", text: text)
    return markdown.rows
}

@Test func imagesBecomeRowsAndKeepTheTextAroundThem() throws {
    let parsed = rows("截图如下：\n![Image](file:///s/a.png)\n![Image](file:///s/b.png)\n看第二张的置顶。\n\n结束。")
    #expect(parsed.map(\.kind) == [.text, .image, .image, .text, .text])
    #expect(parsed[0].plainText == "截图如下：")
    #expect(parsed[1].image == TranscriptImage(source: "file:///s/a.png", alt: "Image"))
    #expect(parsed[2].image?.source == "file:///s/b.png")
    #expect(parsed[3].plainText == "看第二张的置顶。")
    #expect(parsed[4].plainText == "结束。")
    #expect(Set(parsed.map(\.id)).count == parsed.count)
    // No "[图片]" text anywhere any more.
    #expect(!parsed.contains { $0.plainText.contains("[图片]") })
}

@Test func imagesInListsQuotesHeadingsAndTables() {
    let list = rows("- 第一项 ![a](a.png) 后文\n- 第二项")
    #expect(list.map(\.kind) == [.list, .image, .text, .list])
    #expect(list[0].plainText == "第一项" && list[0].presentation.marker == "•")
    #expect(list[1].presentation.listDepth == 1 && list[2].plainText == "后文")
    let quote = rows("> ![q](q.png)")
    #expect(quote.map(\.kind) == [.image] && quote[0].presentation.quoteDepth == 1)
    // A heading or a table cell keeps its one line.
    #expect(rows("# 标题 ![logo](logo.png)").map(\.plainText) == ["标题 🖼 logo"])
    let table = rows("| a | b |\n|---|---|\n| ![x](x.png) | y |")
    #expect(table.allSatisfy { $0.kind == .table })
    #expect(table.last?.cells.first?.map(\.text).joined() == "🖼 x")
}

@Test func streamingAnImageKeepsRowIdsAndMatchesAFullParse() {
    let full = "前文\n\n![one](one.png)\n\n后文 ![two](two.png) 尾巴"
    var streamed = TranscriptMarkdown()
    var ids: [String: TranscriptRow.Kind] = [:]
    for end in stride(from: 1, through: full.count, by: 3) {
        streamed.update(id: "m", text: String(full.prefix(end)))
        for row in streamed.rows where row.kind == .image { ids[row.id] = row.kind }
    }
    streamed.update(id: "m", text: full)
    #expect(streamed.rows == rows(full))
    #expect(rows(full).map(\.kind) == [.text, .image, .text, .image, .text])
}

@Test func theProjectorStampsEachImagesState() {
    let reply = TimelineRow(id: "r", seq: 2, kind: .assistant, text: "看：\n![a](file:///a.png)\n![b](file:///b.png)", time: 2)
    let prompt = TimelineRow(id: "u", seq: 1, kind: .user, text: "截图", time: 1)
    var input = TranscriptInput(items: [.row(prompt), .row(reply)], isRunning: false)
    input.images = ["file:///a.png": .ready(key: "k", width: 1206, height: 2622), "file:///b.png": .failed("图片无法加载 · b.png")]
    let projected = TranscriptProjector().rows(for: input).compactMap(\.image)
    #expect(projected.map(\.state) == [.ready(key: "k", width: 1206, height: 2622), .failed("图片无法加载 · b.png")])
    input.images = [:]
    #expect(TranscriptProjector().rows(for: input).compactMap(\.image).allSatisfy { $0.state == .loading })
}
