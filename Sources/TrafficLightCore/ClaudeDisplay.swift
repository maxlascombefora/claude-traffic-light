import CoreGraphics
import Foundation

/// The bundle id of the Claude desktop app.
public let claudeDesktopBundleId = "com.anthropic.claudefordesktop"

/// The Claude Display: the display that holds the active window of the Claude desktop app.
/// The Lights on it hide, because the app shows the Status of each Session there already.
///
/// `frontmostBundleId` is the bundle id of the frontmost app. `activeWindow` holds the bounds
/// of the front window of that app. `displays` lists the connected displays with their bounds,
/// in the same coordinates as `activeWindow`.
///
/// - nil when the frontmost app is not the Claude desktop app, or it has no window on screen.
/// - nil with fewer than two displays, so the Light on the only display never hides.
/// - A window that spans displays counts on the display that holds most of it.
public func claudeDisplay(frontmostBundleId: String?, activeWindow: CGRect?,
                          displays: [(display: String, bounds: CGRect)]) -> String? {
    guard frontmostBundleId == claudeDesktopBundleId, displays.count >= 2,
          let window = activeWindow else { return nil }
    var best: (display: String, area: CGFloat)?
    for entry in displays {
        let overlap = entry.bounds.intersection(window)
        let area = overlap.isNull ? 0 : overlap.width * overlap.height
        if area > (best?.area ?? 0) { best = (entry.display, area) }
    }
    return best?.display
}
