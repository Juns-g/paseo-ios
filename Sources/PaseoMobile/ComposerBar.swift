// Adapted from monocode/mobile/src/features/sessions/Composer.tsx, monocode/mobile/src/ui/CircleButton.tsx
// and monocode/mobile/src/ui/LiquidView.tsx (MIT, Copyright (c) 2026 Nick).
import SwiftUI

/// The capsule composer: a "+" circle, a multi-line field and a send / stop circle, on one glass capsule.
/// It grows from a capsule into a rounded card as the field wraps; the circles stay at the bottom edge.
struct ComposerBar<PlusMenu: View>: View {
    @Binding var text: String
    let placeholder: String
    /// The right-hand circle is a stop button (a running turn and nothing typed).
    var showsStop = false
    var canSend: Bool
    /// An action is in flight.
    var isBusy = false
    /// A dot on the "+", e.g. when the context window is nearly full.
    var flagsPlus = false
    /// What a long press on send does instead (queue, or send now), while a turn runs.
    var alternateTitle: String?
    var onAlternate: () -> Void = {}
    /// Changing it puts the cursor in the field (text handed over from the transcript's menu).
    var focusRequest = 0
    let onSend: () -> Void
    let onStop: () -> Void
    @ViewBuilder var plusMenu: () -> PlusMenu

    @FocusState private var isFocused: Bool

    private static var buttonSize: CGFloat { 36 }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                plusMenu()
            } label: {
                ComposerCircle(systemImage: "plus", style: .subtle)
                    .overlay(alignment: .topTrailing) {
                        if flagsPlus {
                            Circle().fill(.orange).frame(width: 9, height: 9).offset(x: 1, y: -1)
                        }
                    }
            }
            .accessibilityLabel("更多")
            .disabled(isBusy)

            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...6)
                .focused($isFocused)
                .padding(.vertical, 7)
                .onChange(of: focusRequest) { isFocused = true }

            trailingButton
        }
        .padding(7)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: (Self.buttonSize + 14) / 2))
        .animation(.snappy(duration: 0.2), value: showsStop)
    }

    @ViewBuilder private var trailingButton: some View {
        if isBusy {
            ProgressView()
                .tint(.white)
                .frame(width: Self.buttonSize, height: Self.buttonSize)
                .background(Color.accentColor, in: .circle)
                .accessibilityLabel("正在处理")
        } else if showsStop {
            Button(action: onStop) {
                ComposerCircle(systemImage: "stop.fill", style: .inverted, iconSize: 13)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("停止")
            .disabled(isBusy)
        } else {
            Button(action: onSend) {
                ComposerCircle(systemImage: "arrow.up", style: canSend ? .accent : .disabled)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityLabel("发送")
            .modifier(AlternateSend(title: canSend && !isBusy ? alternateTitle : nil, action: onAlternate))
            .disabled(!canSend || isBusy)
        }
    }
}

/// The send button's long press, as the official app's alternate send.
private struct AlternateSend: ViewModifier {
    let title: String?
    let action: () -> Void

    func body(content: Content) -> some View {
        if let title {
            content
                .contextMenu { Button(title, systemImage: "arrow.uturn.right", action: action) }
                .accessibilityHint("长按可\(title)")
        } else {
            content
        }
    }
}

/// A 36 pt round icon, as Monocode's CircleButton.
struct ComposerCircle: View {
    enum Style { case subtle, accent, inverted, disabled }

    let systemImage: String
    var style: Style = .subtle
    var iconSize: CGFloat = 16

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(width: 36, height: 36)
            .background(background, in: .circle)
            .contentShape(.circle)
            .hoverEffect(.highlight)
    }

    private var foreground: some ShapeStyle {
        switch style {
        case .subtle: AnyShapeStyle(.primary)
        case .accent: AnyShapeStyle(.white)
        case .inverted: AnyShapeStyle(Color(.systemBackground))
        case .disabled: AnyShapeStyle(.secondary)
        }
    }

    private var background: some ShapeStyle {
        switch style {
        case .subtle: AnyShapeStyle(.primary.opacity(0.1))
        case .accent: AnyShapeStyle(Color.accentColor)
        case .inverted: AnyShapeStyle(.primary)
        case .disabled: AnyShapeStyle(.primary.opacity(0.08))
        }
    }
}

/// A menu row with a leading checkmark when selected.
struct ChoiceButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

extension View {
    /// The floating card above the composer: approvals, questions and the usage-limit notice.
    func cardSurface(tint: Color? = nil) -> some View {
        let glass: Glass = tint.map { Glass.regular.tint($0.opacity(0.12)) } ?? .regular
        return padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(glass, in: .rect(cornerRadius: 26))
    }
}
