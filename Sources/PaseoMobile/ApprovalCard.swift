// Adapted from monocode/mobile/src/features/sessions/LiveSessions.tsx (approval look, from its reference screenshots)
// and paseo/packages/app/src/agent-stream/view.tsx (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra);
// monocode/mobile is MIT, Copyright (c) 2026 Nick.
import PaseoCore
import SwiftUI

/// "需要批准": a tool, plan or mode request above the composer, with the tool's input and the buttons
/// the daemon's actions map to (拒绝 / 本次会话允许 / 允许一次; plans keep their own actions).
struct ApprovalCard: View {
    let ref: AgentRef
    let request: PermissionRequest
    /// How many more requests wait behind this one.
    var queued = 0

    @Environment(AppStore.self) private var store
    @State private var respondingID: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(request.kind == "plan" ? "方案待审阅" : "需要批准")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if queued > 0 {
                    Text("还有 \(queued) 个")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Text(title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            if let plan = request.planText, !plan.isEmpty {
                PlanBlock(text: plan)
            } else if let input = request.inputText, !input.isEmpty {
                ParamsBlock(text: input)
            }
            if let rule = request.sessionRule, request.choices.contains(where: { $0.style == .session }) {
                Text("本次会话允许将添加规则：\(rule)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            buttons
        }
        .cardSurface(tint: .orange)
        .failureAlert($failure)
    }

    // MARK: Copy

    private var title: String {
        switch request.kind {
        case "plan":
            return request.title.isEmpty ? "审阅方案" : request.title
        case "tool":
            if let name = request.name, !name.isEmpty { return "允许 \(name)？" }
            return request.title
        default:
            return request.title
        }
    }

    /// The daemon's own description, or its title when that says more than the tool name does.
    private var detail: String? {
        if let description = request.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
            return description
        }
        if request.kind == "tool", let name = request.name, !name.isEmpty,
           !request.title.isEmpty, !request.title.localizedCaseInsensitiveContains(name) {
            return request.title
        }
        return nil
    }

    // MARK: Buttons

    /// A question whose form could not be read still needs a way out.
    private var choices: [PermissionChoice] {
        let choices = request.choices
        if !choices.isEmpty { return choices }
        return [PermissionChoice(
            id: "skip", title: "跳过", style: .deny,
            response: PermissionResponse(behavior: .deny, message: "Dismissed by user"))]
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttonRow }
            VStack(alignment: .leading, spacing: 8) { buttonRow }
        }
        .disabled(respondingID != nil)
    }

    @ViewBuilder private var buttonRow: some View {
        ForEach(choices) { choice in
            Button {
                respond(choice)
            } label: {
                ZStack {
                    Text(choice.title).opacity(respondingID == choice.id ? 0 : 1)
                    if respondingID == choice.id { ProgressView() }
                }
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            }
            .buttonBorderShape(.capsule)
            .modifier(ChoiceButtonStyle(style: choice.style))
        }
    }

    private func respond(_ choice: PermissionChoice) {
        respondingID = choice.id
        failure = nil
        Haptics.play(.light)
        Task {
            do {
                // Stays disabled; once answered the panel hides this card (keyed by its appearance) and shows the next.
                try await store.respond(to: request, of: ref, choice.response)
                Haptics.play(.success)
            } catch {
                respondingID = nil
                Haptics.play(.warning)
                failure = failureText(error)
            }
        }
    }
}

/// Glass for the quiet choices, a prominent capsule for the one that proceeds.
private struct ChoiceButtonStyle: ViewModifier {
    let style: PermissionChoice.Style

    func body(content: Content) -> some View {
        switch style {
        case .once, .primary:
            content.buttonStyle(.glassProminent)
        case .deny:
            content.buttonStyle(.glass).tint(.red)
        case .session, .secondary:
            content.buttonStyle(.glass)
        }
    }
}

// MARK: - Blocks

/// The tool input as monospaced JSON, trimmed to 12 lines until opened, then scrollable.
private struct ParamsBlock: View {
    let text: String
    @State private var expanded = false

    private static let collapsedLines = 12

    private var lineCount: Int { text.split(separator: "\n", omittingEmptySubsequences: false).count }
    private var isLong: Bool { lineCount > Self.collapsedLines }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .vertical) {
                label
                ScrollView { label }
            }
            .frame(maxHeight: expanded ? 300 : .infinity)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
            .onTapGesture { if isLong { withAnimation(.snappy) { expanded.toggle() } } }

            if isLong {
                Button(expanded ? "收起" : "展开全部（\(lineCount) 行）") {
                    withAnimation(.snappy) { expanded.toggle() }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var label: some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
            .lineLimit(expanded ? nil : Self.collapsedLines)
            .truncationMode(.tail)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
    }
}

/// A proposed plan, as Markdown, scrolling within the card.
private struct PlanBlock: View {
    let text: String

    var body: some View {
        ScrollView {
            MarkdownText(text: text, scale: 0.9)
                .padding(10)
        }
        .frame(maxHeight: 260)
        .background(.primary.opacity(0.06), in: .rect(cornerRadius: 12))
    }
}
