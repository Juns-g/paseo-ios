import Foundation
import Testing
@testable import PaseoCore

@Test func menuItemsFollowTheMessageKind() {
    let all = ["conversation", "files", "both"]
    // My prompt: rewind only with a message id, provider support and a writable session.
    #expect(MessageMenu.items(for: .user(messageId: "m1"), text: "修一下", rewindModes: all, canEdit: true)
        == [.copy, .selectText, .editResend, .rewind([.conversation, .files, .both]), .share])
    #expect(MessageMenu.items(for: .user(messageId: "m1"), text: "修一下", rewindModes: ["both", "conversation"], canEdit: true)
        == [.copy, .selectText, .editResend, .rewind([.conversation, .both]), .share])
    #expect(MessageMenu.items(for: .user(messageId: nil), text: "修一下", rewindModes: all, canEdit: true)
        == [.copy, .selectText, .editResend, .share])
    #expect(MessageMenu.items(for: .user(messageId: "m1"), text: "修一下", rewindModes: [], canEdit: true)
        == [.copy, .selectText, .editResend, .share])
    #expect(MessageMenu.items(for: .user(messageId: "m1"), text: "修一下", rewindModes: all, canEdit: false)
        == [.copy, .selectText, .share])
    #expect(MessageMenu.items(for: .user(messageId: "m1"), text: "  ", rewindModes: all, canEdit: true).isEmpty)

    // Replies: plain + Markdown copy, code copy only with code.
    #expect(MessageMenu.items(for: .assistant, text: "**好的**", rewindModes: all, canEdit: true)
        == [.copy, .copyMarkdown, .selectText, .share])
    let code = "看这里：\n\n```swift\nlet a = 1\n```\n"
    #expect(MessageMenu.items(for: .assistant, text: code, rewindModes: [], canEdit: true)
        == [.copy, .copyMarkdown, .copyCode([MessageCodeBlock(language: "swift", code: "let a = 1")]), .selectText, .share])

    #expect(MessageMenu.items(for: .work, text: "Bash ls", rewindModes: all, canEdit: true) == [.copy, .selectText])
    #expect(MessageMenu.items(for: .line, text: "出错了", rewindModes: all, canEdit: true) == [.copy, .selectText])
    #expect(MessageMenu.items(for: .image, text: "", rewindModes: [], canEdit: false) == [.copyImage, .saveImage, .shareImage])
}

@Test func subjectsComeFromTheRowAndItsTimelineRow() {
    #expect(MessageMenu.subject(rowKind: .user, timelineKind: .user, messageId: "m") == .user(messageId: "m"))
    #expect(MessageMenu.subject(rowKind: .code, timelineKind: .assistant, messageId: nil) == .assistant)
    #expect(MessageMenu.subject(rowKind: .image, timelineKind: .assistant, messageId: nil) == .image)
    #expect(MessageMenu.subject(rowKind: .step, timelineKind: .tool, messageId: nil) == .work)
    #expect(MessageMenu.subject(rowKind: .code, timelineKind: .tool, messageId: nil) == .work)
    #expect(MessageMenu.subject(rowKind: .error, timelineKind: .error, messageId: nil) == .line)
    #expect(MessageMenu.subject(rowKind: .fold, timelineKind: nil, messageId: nil) == nil)
    #expect(MessageMenu.subject(rowKind: .footer, timelineKind: .assistant, messageId: nil) == nil)
    #expect(MessageMenu.subject(rowKind: .live, timelineKind: nil, messageId: nil) == nil)
}

@Test func codeBlocksAndPlainText() {
    let markdown = """
    先装依赖：

    ```bash
    npm ci
    npm run build
    ```

    然后 **运行**：

    ~~~
    swift test
    ~~~

        indented code

    行内 `code` 不算。
    """
    let blocks = MessageText.codeBlocks(markdown)
    #expect(blocks == [
        MessageCodeBlock(language: "bash", code: "npm ci\nnpm run build"),
        MessageCodeBlock(language: nil, code: "swift test"),
        MessageCodeBlock(language: nil, code: "indented code"),
    ])
    #expect(blocks.map(\.title) == ["bash · npm ci", "swift test", "indented code"])
    #expect(MessageCodeBlock(language: "json", code: "").title == "json")
    #expect(MessageCodeBlock(language: nil, code: String(repeating: "x", count: 50)).title == String(repeating: "x", count: 40) + "…")

    let plain = MessageText.plain("# 标题\n\n这是 **重要** 的 [链接](https://a.b)。\n\n- 一\n- 二")
    #expect(!plain.contains("**"))
    #expect(!plain.contains("]("))
    #expect(plain.contains("重要"))
    #expect(plain.contains("标题"))
    #expect(MessageText.codeBlocks("没有代码").isEmpty)
}

@MainActor @Test func composerFillsGoIntoTheDraftOnce() {
    let store = AppStore(appVersion: "test", hostStore: HostStore(defaults: UserDefaults(suiteName: "fill-\(UUID())")!))
    let ref = AgentRef(hostID: UUID(), agentId: "a1")
    store.fillComposer(ref, text: "把按钮改成红色", reason: .edit)
    let fill = store.composerFills[ref]
    #expect(fill?.text == "把按钮改成红色")
    // The composer applies it (an empty draft takes it as is) and consumes it.
    #expect(fill?.apply(to: "") == "把按钮改成红色")
    store.consumeComposerFill(ref, id: UUID())
    #expect(store.composerFills[ref] != nil)
    store.consumeComposerFill(ref, id: fill!.id)
    #expect(store.composerFills[ref] == nil)

    // 编辑后重发 keeps what was typed; a rewind restores only into an empty draft.
    #expect(ComposerFill(text: "原文", reason: .edit).apply(to: "我正在写") == "我正在写\n\n原文")
    #expect(ComposerFill(text: "原文", reason: .edit).apply(to: "我正在写\n\n原文") == "我正在写\n\n原文")
    #expect(ComposerFill(text: "原文", reason: .rewind).apply(to: "我正在写") == "我正在写")
    #expect(ComposerFill(text: "原文", reason: .rewind).apply(to: " \n") == "原文")
    #expect(RewindMode.conversation.restoresComposer && RewindMode.both.restoresComposer && !RewindMode.files.restoresComposer)
}
