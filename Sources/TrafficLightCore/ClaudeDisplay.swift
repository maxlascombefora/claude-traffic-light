import CoreGraphics
import Foundation

/// The bundle id of the Claude desktop app.
public let claudeDesktopBundleId = "com.anthropic.claudefordesktop"

/// The Claude Display: the display that holds the active window of the Claude desktop app.
/// The Lights on it are see-through (see `lightIsSeeThrough`), because the app shows the
/// Status of each Session there already.
///
/// `frontmostBundleId` is the bundle id of the frontmost app. `activeWindow` holds the bounds
/// of the front window of that app. `displays` lists the connected displays with their bounds,
/// in the same coordinates as `activeWindow`.
///
/// - nil when the frontmost app is not the Claude desktop app.
/// - With one display, that display is the Claude Display and `activeWindow` is not read. A
///   switch to the app on another Space activates the app before its window is on screen, so
///   a wait for the window leaves the Light opaque while the Spaces slide.
/// - With more displays, nil when the app has no window on screen. A window that spans
///   displays counts on the display that holds most of it.
public func claudeDisplay(frontmostBundleId: String?, activeWindow: CGRect?,
                          displays: [(display: String, bounds: CGRect)]) -> String? {
    guard frontmostBundleId == claudeDesktopBundleId else { return nil }
    if displays.count == 1 { return displays[0].display }
    guard let window = activeWindow else { return nil }
    var best: (display: String, area: CGFloat)?
    for entry in displays {
        let overlap = entry.bounds.intersection(window)
        let area = overlap.isNull ? 0 : overlap.width * overlap.height
        if area > (best?.area ?? 0) { best = (entry.display, area) }
    }
    return best?.display
}

/// Whether a Light is see-through. A Light on the Claude Display is see-through, so it does
/// not cover the Claude window. A red or yellow Status needs me, so that Light is opaque on
/// each display.
public func lightIsSeeThrough(onClaudeDisplay: Bool, status: Status) -> Bool {
    onClaudeDisplay && status != .blocked && status != .yourTurn
}
