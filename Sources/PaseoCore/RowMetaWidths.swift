import CoreGraphics

/// How a list row's second line shares its width. Its fixed parts (host badge, sub-agent count, provider
/// mark, spacing) come off first; the two flexible parts are the place (branch · project, or a state) and
/// the model name. The place keeps at least its floor (the branch's first eight characters) before the
/// model gives anything up; above that the model keeps its whole name and the place takes the rest,
/// cutting its tail: the project first, then the branch.
public enum RowMetaWidths {
    public static func allocate(available: CGFloat, place: CGFloat, placeFloor: CGFloat, model: CGFloat) -> (place: CGFloat, model: CGFloat) {
        let available = max(0, available)
        let place = max(0, place), model = max(0, model)
        guard place + model > available else { return (place, model) }
        let floor = min(max(0, placeFloor), place)
        let placeWidth = min(available, max(floor, available - model))
        return (placeWidth, available - placeWidth)
    }
}

/// Whether the transcript follows the reply down. A scroll the user is moving (a drag, or the fling
/// after it) follows only while it is near the end, so one that starts at the end and carries on up stops
/// following; the next frame (streamed text, an image that loaded) then leaves it where it is.
public enum TranscriptFollow {
    public static let nearEnd: CGFloat = 70

    public static func follows(contentHeight: CGFloat, viewportHeight: CGFloat, offset: CGFloat) -> Bool {
        contentHeight - viewportHeight - offset < nearEnd
    }
}
