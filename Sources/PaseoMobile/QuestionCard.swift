// Adapted from monocode/mobile/src/features/sessions/LiveSessions.tsx (question look, from its reference screenshots)
// and paseo/packages/app/src/components/question-form-card.tsx (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra);
// monocode/mobile is MIT, Copyright (c) 2026 Nick.
import PaseoCore
import SwiftUI

/// A "question" request (Claude's AskUserQuestion and its equivalents): header and 跳过, the question,
/// single- or multi-select options with descriptions, an optional typed answer, and 继续 / 发送.
/// Several questions are paged ("第 N / M 题"); answers go back by question header, as the official app does.
struct QuestionCard: View {
    let ref: AgentRef
    let request: PermissionRequest
    var queued = 0

    @Environment(AppStore.self) private var store
    @State private var form: QuestionForm
    @State private var index = 0
    /// Questions whose typed answer is open, for those that also have options.
    @State private var otherOpen: Set<Int> = []
    @State private var isResponding = false
    @State private var failure: String?
    @FocusState private var otherFocused: Bool

    init(ref: AgentRef, request: PermissionRequest, queued: Int = 0) {
        self.ref = ref
        self.request = request
        self.queued = queued
        _form = State(initialValue: QuestionForm(request.questions ?? []))
    }

    private var questions: [PermissionQuestion] { form.questions }
    private var question: PermissionQuestion { questions[min(index, questions.count - 1)] }
    private var isLast: Bool { index >= questions.count - 1 }

    var body: some View {
        if questions.isEmpty {
            EmptyView()
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Text(question.question)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            if question.multiSelect {
                Text("可多选")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ViewThatFits(in: .vertical) {
                optionList
                ScrollView { optionList }
            }
            .frame(maxHeight: 280)
            footer
        }
        .cardSurface()
        .disabled(isResponding)
        .failureAlert($failure)
    }

    // MARK: Header / footer

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "bubble.left")
                .font(.caption)
            Text(question.header)
                .font(.caption)
                .lineLimit(1)
            Spacer(minLength: 8)
            if queued > 0 {
                Text("还有 \(queued) 个")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            if questions.count > 1 {
                Text("第 \(index + 1) / \(questions.count) 题")
                    .font(.caption)
                    .monospacedDigit()
            }
            Button(form.dismissLabel) { respond(form.dismissal) }
                .font(.caption.weight(.medium))
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .padding(.leading, 4)
        }
        .foregroundStyle(.secondary)
    }

    private var footer: some View {
        HStack {
            if index > 0 {
                Button("上一题") { withAnimation(.snappy) { index -= 1 } }
                    .buttonStyle(.glass)
            }
            Spacer()
            Button(isLast ? "发送" : "继续") {
                if isLast {
                    respond(form.submission)
                } else {
                    Haptics.play(.light)
                    withAnimation(.snappy) { index += 1 }
                }
            }
            .buttonStyle(.glassProminent)
            .disabled(!(isLast ? form.isComplete : form.isAnswered(index)))
        }
        .font(.subheadline.weight(.medium))
    }

    // MARK: Options

    private var optionList: some View {
        VStack(spacing: 8) {
            ForEach(Array(question.options.enumerated()), id: \.offset) { offset, option in
                row(selected: form.isSelected(offset, in: index)) {
                    form.toggle(offset, in: index)
                    otherOpen.remove(index)
                    Haptics.play(.light)
                } content: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.label)
                            .font(.subheadline)
                        if let description = option.description, !description.isEmpty {
                            Text(description)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if form.showsTextInput(index) {
                if question.options.isEmpty {
                    answerField
                } else {
                    // The field sits outside the row's button so it takes its own taps.
                    let open = otherOpen.contains(index)
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            toggleOther()
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                mark(selected: open)
                                Text("其他")
                                    .font(.subheadline)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(open ? .isSelected : [])
                        if open { answerField }
                    }
                    .modifier(RowChrome(selected: open))
                }
            }
        }
    }

    private var answerField: some View {
        TextField(question.placeholder ?? "输入你的回答", text: Binding(
            get: { form.otherText(for: index) },
            set: { form.setOther($0, for: index) }
        ), axis: .vertical)
            .lineLimit(1...4)
            .font(.subheadline)
            .focused($otherFocused)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.primary.opacity(0.07), in: .rect(cornerRadius: 10))
    }

    private func toggleOther() {
        Haptics.play(.light)
        if otherOpen.contains(index) {
            otherOpen.remove(index)
            form.setOther("", for: index)
            otherFocused = false
        } else {
            otherOpen.insert(index)
            if !question.multiSelect { form.clearSelection(index) }
            otherFocused = true
        }
    }

    private func mark(selected: Bool) -> some View {
        let name = question.multiSelect
            ? (selected ? "checkmark.square.fill" : "square")
            : (selected ? "checkmark.circle.fill" : "circle")
        return Image(systemName: name)
            .font(.body)
            .foregroundStyle(selected ? Color.accentColor : .secondary)
    }

    /// One tappable option row with a radio or checkbox mark.
    private func row(selected: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                mark(selected: selected)
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .modifier(RowChrome(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Respond

    private func respond(_ response: PermissionResponse) {
        isResponding = true
        failure = nil
        otherFocused = false
        Haptics.play(.light)
        Task {
            do {
                // Stays disabled; once answered the panel hides this card (keyed by its appearance) and shows the next.
                try await store.respond(to: request, of: ref, response)
                Haptics.play(.success)
            } catch {
                isResponding = false
                Haptics.play(.warning)
                failure = failureText(error)
            }
        }
    }
}

/// The tinted rounded background of an option row.
private struct RowChrome: ViewModifier {
    let selected: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06), in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1)
            }
    }
}
