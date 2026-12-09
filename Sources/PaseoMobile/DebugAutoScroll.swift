import SwiftUI

#if DEBUG
/// Simulator recordings of the title bar while a list scrolls (there's no touch input to drive it):
/// `-PaseoAutoScroll YES` scrolls to `bottom`, back to `top`, and again, a few seconds apart.
struct DebugAutoScroll<ID: Hashable>: ViewModifier {
    let top: ID?
    let bottom: ID?

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.task(id: bottom) {
                guard UserDefaults.standard.bool(forKey: "PaseoAutoScroll"), let top, let bottom else { return }
                for _ in 0..<2 {
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation(.easeInOut(duration: 1.2)) { proxy.scrollTo(bottom, anchor: .bottom) }
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation(.easeInOut(duration: 1.2)) { proxy.scrollTo(top, anchor: .top) }
                }
            }
        }
    }
}
#endif

extension View {
    /// DEBUG only (see `DebugAutoScroll`); nothing in release builds.
    @ViewBuilder
    func debugAutoScroll<ID: Hashable>(top: ID?, bottom: ID?) -> some View {
        #if DEBUG
        modifier(DebugAutoScroll(top: top, bottom: bottom))
        #else
        self
        #endif
    }
}
