// MarkdownUI predates Swift 6: its theme closures trip Swift 6.4's isolated-conformance
// checks when written in a Swift 6 target, so the theme lives in this Swift 5 module.
import MarkdownUI
import SwiftUI

extension Theme {
    /// Close to the system look: body text, semibold headings, rounded code blocks
    /// on a quaternary fill, hairline table rules.
    public static let paseo = Theme()
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.88))
            BackgroundColor(Color.primary.opacity(0.07))
        }
        .link { ForegroundColor(Color.accentColor) }
        .heading1 { configuration in
            configuration.label
                .markdownMargin(top: .em(1), bottom: .em(0.5))
                .markdownTextStyle { FontWeight(.bold); FontSize(.em(1.4)) }
        }
        .heading2 { configuration in
            configuration.label
                .markdownMargin(top: .em(1), bottom: .em(0.5))
                .markdownTextStyle { FontWeight(.bold); FontSize(.em(1.25)) }
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.9), bottom: .em(0.4))
                .markdownTextStyle { FontWeight(.semibold); FontSize(.em(1.1)) }
        }
        .heading4 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.8), bottom: .em(0.4))
                .markdownTextStyle { FontWeight(.semibold) }
        }
        .paragraph { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(0.2))
                .markdownMargin(top: .zero, bottom: .em(0.75))
        }
        .listItem { configuration in
            configuration.label.markdownMargin(top: .em(0.2))
        }
        .blockquote { configuration in
            configuration.label
                .markdownTextStyle { ForegroundColor(.secondary) }
                .relativePadding(.leading, length: .em(0.9))
                .overlay(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(width: 3)
                }
                .markdownMargin(top: .zero, bottom: .em(0.75))
        }
        .codeBlock { configuration in
            ScrollView(.horizontal) {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.2))
                    .markdownTextStyle {
                        FontFamilyVariant(.monospaced)
                        FontSize(.em(0.82))
                    }
                    .padding(12)
            }
            .background(.fill.quaternary, in: .rect(cornerRadius: 12))
            .markdownMargin(top: .zero, bottom: .em(0.75))
        }
        .table { configuration in
            ScrollView(.horizontal) {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownTableBorderStyle(.init(color: Color.secondary.opacity(0.35)))
            }
            .markdownMargin(top: .zero, bottom: .em(0.75))
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    FontSize(.em(0.9))
                    if configuration.row == 0 { FontWeight(.semibold) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .relativePadding(.horizontal, length: .em(0.6))
                .relativePadding(.vertical, length: .em(0.35))
        }
        .thematicBreak {
            Divider().markdownMargin(top: .em(1), bottom: .em(1))
        }
}
