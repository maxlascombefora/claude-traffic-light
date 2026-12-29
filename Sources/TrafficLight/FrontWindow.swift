import AppKit

/// Reads the front window of another app from the WindowServer window list.
///
/// The list gives the owner and the bounds of each window with no extra permission. Only the
/// window title needs Screen Recording, and this does not read it.
enum FrontWindow {
    /// The bounds of the front window of process `pid`, in Core Graphics display coordinates
    /// (origin at the top left of the main display, the same as `CGDisplayBounds`). nil when
    /// the process has no window on screen.
    ///
    /// The list is ordered front to back, so the first match is the front window. Only normal
    /// windows count (layer 0). A window with alpha 0 is skipped: the Claude desktop app keeps
    /// an invisible layer 0 strip above its main window.
    static func bounds(pid: pid_t) -> CGRect? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        for window in list {
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let dictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
            else { continue }
            return bounds
        }
        return nil
    }
}
