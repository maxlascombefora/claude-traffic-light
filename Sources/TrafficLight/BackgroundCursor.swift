import AppKit

/// Lets this app set the cursor while it is not the active application.
///
/// macOS shows cursor changes from the active application only. A Light is a non-activating
/// panel, so by default `NSCursor.set()` changes `NSCursor.current` and the cursor on screen
/// stays the same. The WindowServer connection property `SetsCursorInBackground` removes that
/// limit for this process.
///
/// The property is private API. The two symbols are resolved at run time: on a macOS release
/// without them, `enable()` does nothing and a drag keeps the cursor of the frontmost app.
enum BackgroundCursor {
    static func enable() {
        typealias DefaultConnection = @convention(c) () -> Int32
        typealias SetConnectionProperty =
            @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

        let allImages = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
        guard let connectionSymbol = dlsym(allImages, "_CGSDefaultConnection"),
              let setPropertySymbol = dlsym(allImages, "CGSSetConnectionProperty") else { return }

        let connection = unsafeBitCast(connectionSymbol, to: DefaultConnection.self)()
        let setProperty = unsafeBitCast(setPropertySymbol, to: SetConnectionProperty.self)
        _ = setProperty(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}
