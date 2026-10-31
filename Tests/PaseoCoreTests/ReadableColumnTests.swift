import CoreGraphics
import Testing
@testable import PaseoCore

@Test func phonesAndNarrowWindowsUseTheirWholeWidth() {
    for width: CGFloat in [375, 402, 440, 507, 760] {
        let column = ReadableColumn.frame(in: width, scale: 3)
        #expect(column.x == 0 && column.width == width)
    }
    #expect(ReadableColumn.frame(in: 0).width == 0)
}

@Test func wideIPadWindowsCentreTheColumnOnWholePixels() {
    // 11-inch landscape with the sidebar (detail ≈ 874), without it (1194), and portrait (834).
    let withSidebar = ReadableColumn.frame(in: 874, scale: 2)
    #expect(withSidebar.width == ReadableColumn.maxWidth && withSidebar.x == 57)
    let full = ReadableColumn.frame(in: 1194, scale: 2)
    #expect(full.x == 217 && full.x * 2 + full.width == 1194)
    let portrait = ReadableColumn.frame(in: 834, scale: 2)
    #expect(portrait.x == 37)
    // Odd leftovers round down to a pixel, never past the centre.
    let odd = ReadableColumn.frame(in: 761, scale: 2)
    #expect(odd.x == 0.5 && odd.width == ReadableColumn.maxWidth)
    #expect(ReadableColumn.frame(in: 761.4, scale: 1).x == 0)
}

@Test func theColumnCentresBesideTheFloatingSidebarNeverUnderIt() {
    // 11-inch landscape (1210 wide) with the 320 pt sidebar over the detail's leading edge.
    let shown = ReadableColumn.frame(in: 1210, leading: 320, scale: 2)
    #expect(shown.width == ReadableColumn.maxWidth)
    #expect(shown.x >= 320)
    // Same centre line as the composer, which SwiftUI centres in the safe area: (320 + 1210) / 2.
    #expect(abs((shown.x + shown.width / 2) - 765) <= 0.5)
    // Sidebar hidden: centred on the full width.
    let hidden = ReadableColumn.frame(in: 1210, scale: 2)
    #expect(hidden.x == 225)
    // Portrait with the sidebar shown: the region beside it (834 - 320) is narrower than the column.
    let portrait = ReadableColumn.frame(in: 834, leading: 320, scale: 2)
    #expect(portrait.x == 320 && portrait.width == 514)
    // A trailing inset (a right-hand inspector, a notch side) counts the same way.
    let both = ReadableColumn.frame(in: 1210, leading: 100, trailing: 150, scale: 1)
    #expect(both.x == 200 && both.width == ReadableColumn.maxWidth)
    // Insets wider than the view leave nothing rather than a negative width.
    #expect(ReadableColumn.frame(in: 300, leading: 400).width == 0)
}

// MARK: - Full-screen image

@Test func aTallScreenshotFitsBelowTheTopBar() {
    // iPad landscape (1210 × 834) with a 74 pt top bar and a 20 pt home indicator; a 1080 × 2340 screenshot.
    let image = CGSize(width: 1080, height: 2340)
    let scale = ImageFit.scale(image: image, viewport: CGSize(width: 1210, height: 834), top: 74, bottom: 20)
    let height = image.height * scale
    #expect(abs(height - 740) < 0.001)
    let top = ImageFit.leadingInset(content: height, viewport: 834, start: 74, end: 20)
    #expect(abs(top - 74) < 0.001)
    #expect(abs(ImageFit.trailingInset(content: height, viewport: 834, leading: top) - 20) < 0.001)
    // Before: fitted to the whole height, its top 74 pt sat under the bar.
    #expect(image.height * ImageFit.scale(image: image, viewport: CGSize(width: 1210, height: 834)) > 834 - 0.001)
    // Horizontally it is centred in the screen.
    let width = image.width * scale
    #expect(abs(ImageFit.leadingInset(content: width, viewport: 1210, start: 0, end: 0) - (1210 - width) / 2) < 0.001)
}

@Test func zoomingMovesSmoothlyFromTheFreeAreaToTheWholeScreen() {
    var previous = ImageFit.leadingInset(content: 100, viewport: 834, start: 74, end: 20)
    #expect(abs(previous - (74 + (740 - 100) / 2)) < 0.001)
    for content in stride(from: CGFloat(101), through: 2000, by: 1) {
        let inset = ImageFit.leadingInset(content: content, viewport: 834, start: 74, end: 20)
        #expect(inset <= previous + 0.001 && previous - inset <= 1.001)
        #expect(inset >= 0 && inset + content <= max(834, content) + 0.001)
        previous = inset
    }
    // As tall as the screen or taller: edge to edge.
    #expect(ImageFit.leadingInset(content: 834, viewport: 834, start: 74, end: 20) == 0)
    #expect(ImageFit.leadingInset(content: 3000, viewport: 834, start: 74, end: 20) == 0)
    // Bars hidden: centred in the whole screen.
    #expect(ImageFit.leadingInset(content: 434, viewport: 834, start: 0, end: 0) == 200)
}
