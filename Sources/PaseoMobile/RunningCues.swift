// Adapted from monocode/mobile/src/features/sessions/TerminalSpinner.tsx (MIT, Copyright (c) 2026 Nick).
// The shimmer (ui/Shimmer.tsx) lives with the live transcript line in TranscriptRowView.swift.
import SwiftUI
import UIKit

/// One clock for every spinner on screen, so they step together rather than each on
/// its own timer, and none runs while none is shown. UIKit rows subscribe with `observe`.
@MainActor @Observable
final class SpinnerClock {
    static let shared = SpinnerClock()
    /// Same frames and speed as the desktop TerminalSpinner.
    static let frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    static let interval: TimeInterval = 0.08

    private(set) var frame = 0
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var listeners: [Int: @MainActor (Int) -> Void] = [:]
    @ObservationIgnored private var nextToken = 0

    var glyph: String { Self.frames[frame] }

    func retain() {
        users += 1
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func release() {
        users = max(0, users - 1)
        if users == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    /// Calls `listener` on every step until `cancel` is called with the returned token.
    func observe(_ listener: @escaping @MainActor (Int) -> Void) -> Int {
        nextToken += 1
        listeners[nextToken] = listener
        retain()
        return nextToken
    }

    func cancel(_ token: Int) {
        guard listeners.removeValue(forKey: token) != nil else { return }
        release()
    }

    private func tick() {
        frame = (frame + 1) % Self.frames.count
        for listener in listeners.values { listener(frame) }
    }
}

extension EnvironmentValues {
    /// Holds the spinners under it still, say in a section that is collapsed.
    @Entry var spinnersPaused = false
}

/// Braille terminal spinner, stepping on the shared clock while on screen.
struct TerminalSpinner: View {
    @Environment(\.spinnersPaused) private var paused
    @State private var shown = false

    var body: some View {
        let clock = SpinnerClock.shared
        Text(shown && !paused ? clock.glyph : SpinnerClock.frames[0])
            .monospaced()
            .accessibilityHidden(true)
            .onAppear {
                shown = true
                clock.retain()
            }
            .onDisappear {
                shown = false
                clock.release()
            }
    }
}
