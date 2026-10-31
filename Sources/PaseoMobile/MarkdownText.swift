import MarkdownUI
import PaseoMarkdownTheme
import SwiftUI

/// Assistant Markdown (GFM: lists, headings, code, quotes, tables) via MarkdownUI,
/// sized by the conversation text-size setting.
struct MarkdownText: View {
    let text: String
    var scale: CGFloat = 1
    @Environment(\.conversationFontSize) private var fontSize

    var body: some View {
        Markdown(text)
            .markdownTheme(.paseo)
            .markdownTextStyle { FontSize(fontSize * scale) }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension EnvironmentValues {
    /// Base point size for conversation text, from 设置 › 外观.
    @Entry var conversationFontSize: CGFloat = 17
}
