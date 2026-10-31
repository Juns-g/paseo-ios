// Adapted from monocode/mobile/src/features/sessions/SessionErrorSheet.tsx,
// monocode/mobile/src/features/sessions/sessionError.ts and the usage-limit card in its
// reference screenshots (MIT, Copyright (c) 2026 Nick).
import PaseoCore
import SwiftUI
import UIKit

/// A failed turn's error in the transcript: "无法继续 · 查看详情", opening the details sheet.
struct SessionErrorCard: View {
    let text: String
    @State private var showsDetails = false

    private var info: SessionErrorInfo { SessionError.classify(text) }

    var body: some View {
        Button {
            showsDetails = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: info.kind == .auth ? "lock" : "exclamationmark.bubble")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                Text("\(Text(info.title).fontWeight(.medium))\(Text(" · 查看详情").foregroundStyle(.secondary))")
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: 18))
            .contentShape(.rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(info.title)，查看详情")
        .sheet(isPresented: $showsDetails) {
            SessionErrorSheet(text: text)
        }
    }
}

/// The error in full: what it means, what to do, the original text, and a copy button.
struct SessionErrorSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var info: SessionErrorInfo { SessionError.classify(text) }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: info.kind == .auth ? "lock.fill" : "exclamationmark.bubble.fill")
                .font(.system(size: 28))
                .foregroundStyle(Color.accentColor)
                .frame(width: 72, height: 72)
                .background(Color.accentColor.opacity(0.1), in: .circle)
                .padding(.top, 8)
            Text(info.title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            ScrollView {
                VStack(spacing: 16) {
                    if info.kind == .generic {
                        Text(info.details.isEmpty ? info.message : info.details)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                    } else {
                        Text(info.message)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if let line = info.resetLine() {
                            Label(line, systemImage: "clock")
                                .font(.subheadline.weight(.medium))
                        }
                        if let recovery = info.recovery {
                            Label {
                                Text(recovery)
                                    .foregroundStyle(.secondary)
                            } icon: {
                                Image(systemName: "desktopcomputer")
                                    .foregroundStyle(.secondary)
                            }
                            .font(.subheadline)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 18))
                        }
                        if !info.details.isEmpty { details }
                    }
                }
                .frame(maxWidth: .infinity)
            }

            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = info.details
                    Haptics.play(.success)
                    copied = true
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                Button("知道了") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
        .presentationDragIndicator(.visible)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("详情")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(info.details)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.primary.opacity(0.05), in: .rect(cornerRadius: 14))
        }
    }
}

/// Above the composer when the agent stopped on a usage limit: when it resets, and 继续 to carry on.
/// Monocode's "Resume at reset" (a scheduled resume) is deferred: it needs a schedule Paseo has not been
/// asked about from here.
struct UsageLimitCard: View {
    let info: SessionErrorInfo
    let onContinue: () async throws -> Void

    @State private var isSending = false
    @State private var failure: String?
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(info.title)
                .font(.headline)
            // Re-read the clock so "还有 2小时27分" counts down while the card is open.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(summary(now: context.date))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("详情") { showsDetails = true }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    send()
                } label: {
                    ZStack {
                        Text("继续").opacity(isSending ? 0 : 1)
                        if isSending { ProgressView() }
                    }
                    .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .disabled(isSending)
            }
        }
        .cardSurface(tint: .yellow)
        .failureAlert($failure)
        .sheet(isPresented: $showsDetails) {
            SessionErrorSheet(text: info.details)
        }
    }

    private func summary(now: Date) -> String {
        guard let line = info.resetLine(now: now) else { return info.message }
        return "对话已保存，\(line)"
    }

    private func send() {
        isSending = true
        failure = nil
        Haptics.play(.light)
        Task {
            defer { isSending = false }
            do {
                try await onContinue()
                Haptics.play(.success)
            } catch {
                Haptics.play(.warning)
                failure = failureText(error)
            }
        }
    }
}
