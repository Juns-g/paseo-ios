// The width follows paseo/packages/app/src/styles/theme.ts (DEFAULT_CONTENT_MAX_WIDTH, Apache-2.0,
// Copyright (c) 2025-present Mohamed Boudra), narrowed so iPad portrait keeps visible margins.
import CoreGraphics

/// The conversation's readable column: on a wide iPad window the transcript, cards and composer sit in
/// one centred column while the background stays full width. Narrower windows (every iPhone, Slide Over,
/// a narrow Split View) use their whole width, so nothing changes there.
public enum ReadableColumn {
    /// About 45 Chinese characters a line at the default text size, as chat apps on iPad read.
    public static let maxWidth: CGFloat = 760

    /// The column's leading edge and width in a view `width` wide, on whole pixels. `leading` and
    /// `trailing` are the view's horizontal safe-area insets: the iPad's floating sidebar lies over the
    /// detail's leading edge, so the column centres in what is left beside it (where SwiftUI places
    /// the composer), never under the sidebar.
    public static func frame(in width: CGFloat, leading: CGFloat = 0, trailing: CGFloat = 0, scale: CGFloat = 1) -> (x: CGFloat, width: CGFloat) {
        let leading = max(0, leading)
        let available = max(0, width - leading - max(0, trailing))
        guard available > maxWidth else { return (leading, available) }
        let scale = max(1, scale)
        let x = ((leading + (available - maxWidth) / 2) * scale).rounded(.down) / scale
        return (x, maxWidth)
    }
}

/// Where a full-screen image sits, as Photos places it: at zoom 1 it fits the area left free by the bars
/// (the top bar, the home indicator, a landscape iPhone's sides) and is centred there; zoomed in it may use
/// the whole screen.
public enum ImageFit {
    /// The scale that fits `image` inside `viewport` less the bars' insets.
    public static func scale(image: CGSize, viewport: CGSize, top: CGFloat = 0, left: CGFloat = 0,
                             bottom: CGFloat = 0, right: CGFloat = 0) -> CGFloat {
        guard image.width > 0, image.height > 0 else { return 1 }
        let width = max(1, viewport.width - max(0, left) - max(0, right))
        let height = max(1, viewport.height - max(0, top) - max(0, bottom))
        return min(width / image.width, height / image.height)
    }

    /// The scroll view's leading content inset along one axis. Content no longer than the free area is
    /// centred in it; as it grows (zooming) it moves smoothly towards the centre of the whole screen, and
    /// once it is as long as the screen the inset is 0 and it scrolls edge to edge.
    public static func leadingInset(content: CGFloat, viewport: CGFloat, start: CGFloat, end: CGFloat) -> CGFloat {
        let free = max(0, viewport - max(0, start) - max(0, end))
        let inFree = max(0, start) + (free - content) / 2
        return max(0, min(inFree, viewport - content))
    }

    /// The trailing inset that goes with `leadingInset`, so the content can't scroll off its place.
    public static func trailingInset(content: CGFloat, viewport: CGFloat, leading: CGFloat) -> CGFloat {
        max(0, viewport - content - leading)
    }
}
