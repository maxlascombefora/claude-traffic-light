import AppKit
import TrafficLightCore

/// One on-screen Light: its own borderless panel, with its own position and Lamp Diameter.
///
/// The app can show several — spread across screens, or side by side on one — and they all
/// display the same Aggregate Status, since Status is a property of the Sessions, not of any
/// particular Light. Position and size are per-Light and persisted as a set (see
/// `AppDelegate.saveLights`).
final class Light {
    private let panel: NSPanel
    private let view: LampView
    /// The app owns every Light, so this back-reference is unowned to avoid a cycle.
    private unowned let app: AppDelegate

    private(set) var diameter: CGFloat

    var status: Status {
        get { view.status }
        set { view.status = newValue }
    }

    var awayMode: Bool {
        get { view.awayMode }
        set { view.awayMode = newValue }
    }

    /// Hidden while this Light sits on the Claude Display (see `claudeDisplay`). The panel
    /// becomes transparent and lets each click through to the window below. Its position,
    /// Lamp Diameter and Status stay.
    ///
    /// The panel is not ordered out. In measurements an ordered-out panel stayed in the
    /// on-screen window list until the Space slide ended, so the Light moved in with the
    /// Claude window and then went away.
    ///
    /// The Light hides at once and shows again after `showDelay`. Without the delay, a switch
    /// from the Claude desktop app to an app on another Space showed the Light, moved it off
    /// screen, and moved it in again with the new Space. A Light that must hide again during
    /// the delay stays hidden.
    var hidden = false {
        didSet {
            guard hidden != oldValue else { return }
            pendingShow?.cancel()
            pendingShow = nil
            if hidden {
                panel.alphaValue = 0
                panel.ignoresMouseEvents = true
                return
            }
            let show = DispatchWorkItem { [weak self] in
                guard let self, !self.hidden else { return }
                self.panel.alphaValue = 1
                self.panel.ignoresMouseEvents = false
            }
            pendingShow = show
            DispatchQueue.main.asyncAfter(deadline: .now() + Light.showDelay, execute: show)
        }
    }
    /// How long a hidden Light waits before it shows again, in seconds.
    static let showDelay: TimeInterval = 1.0
    private var pendingShow: DispatchWorkItem?

    var frame: NSRect { panel.frame }
    /// The screen the Light currently sits on, falling back to the main one while off-screen.
    var screen: NSScreen? { panel.screen ?? NSScreen.main }
    /// The screen the panel is on. nil while off-screen, so a Last Placement is never recorded
    /// against a display the Light does not sit on.
    var panelScreen: NSScreen? { panel.screen }

    /// The Home Display: the display this Light belongs to. Set when the Light is made and when
    /// I move or resize it. It is not read from the panel later: macOS moves the panel of a
    /// disconnected display to another display before the app hears of the change.
    private(set) var homeDisplay: String?
    /// Where the Light sits inside its Home Display: the panel origin less the origin of the
    /// display frame. Screen coordinates start at the main display, so they all change when
    /// the main display connects or disconnects. This offset does not.
    private var homeOffset: CGPoint?

    /// `home` names the Home Display. Without it, the display under `origin` is the home.
    init(diameter: CGFloat, origin: NSPoint, home: String? = nil, app: AppDelegate) {
        self.app = app
        self.diameter = LampMetrics.clamp(diameter)

        let size = LampMetrics.panelSize(diameter: self.diameter)
        panel = NSPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = false

        view = LampView(frame: NSRect(origin: .zero, size: size))
        panel.contentView = view

        view.light = self
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        homeDisplay = home ?? panel.screen?.displayKey
        if let screen = homeDisplay.flatMap(NSScreen.with(displayKey:)) { noteOffset(in: screen) }
    }

    /// I moved or resized this Light: the display it sits on now is its Home Display.
    func adoptCurrentDisplay() {
        guard let screen = panel.screen, let display = screen.displayKey else { return }
        homeDisplay = display
        noteOffset(in: screen)
    }

    private func noteOffset(in screen: NSScreen) {
        homeOffset = CGPoint(x: panel.frame.minX - screen.frame.minX,
                             y: panel.frame.minY - screen.frame.minY)
    }

    /// Put the Light back at its place inside `screen`, its Home Display, after the displays
    /// change. The place is kept as it is when it is fully on that display. If not (a smaller
    /// resolution), it is clamped to the visible area. Returns true when the Light moved.
    @discardableResult
    func returnHome(to screen: NSScreen) -> Bool {
        guard let offset = homeOffset else { return false }
        var origin = NSPoint(x: screen.frame.minX + offset.x, y: screen.frame.minY + offset.y)
        if !screen.frame.contains(NSRect(origin: origin, size: panel.frame.size)) {
            origin = Light.clamped(origin: origin, size: panel.frame.size, on: screen)
        }
        guard origin != panel.frame.origin else { return false }
        panel.setFrameOrigin(origin)
        return true
    }

    // MARK: - size

    /// Resize while holding one point of the frame still: `anchor` is that point in screen
    /// coordinates, `unit` says which corner of the frame it is (0 = min, 1 = max, per axis).
    /// Clamped to `LampMetrics` bounds; no-op when nothing changes.
    func setDiameter(_ diameter: CGFloat, anchor: NSPoint, unit: CGPoint) {
        let clamped = LampMetrics.clamp(diameter)
        guard clamped != self.diameter else { return }
        self.diameter = clamped
        let size = LampMetrics.panelSize(diameter: clamped)
        panel.setFrame(NSRect(x: anchor.x - unit.x * size.width,
                              y: anchor.y - unit.y * size.height,
                              width: size.width, height: size.height),
                       display: true)
        view.frame = NSRect(origin: .zero, size: size)
        view.needsDisplay = true
    }

    /// Top-left of the panel: the anchor for size changes that don't come from a corner drag.
    private var topLeftAnchor: (anchor: NSPoint, unit: CGPoint) {
        (NSPoint(x: panel.frame.minX, y: panel.frame.maxY), CGPoint(x: 0, y: 1))
    }

    func setDiameterFromMenu(_ diameter: CGFloat) {
        let pin = topLeftAnchor
        setDiameter(diameter, anchor: pin.anchor, unit: pin.unit)
        app.lightDidChange(self)
    }

    func resetSize() {
        setDiameterFromMenu(LampMetrics.defaultDiameter)
    }

    // MARK: - position

    /// Back to the default spot — the top-right of the screen this Light is on.
    func resetPosition() {
        guard let screen = screen else { return }
        panel.setFrameOrigin(Light.defaultOrigin(on: screen, size: panel.frame.size))
        app.lightDidChange(self)
    }

    /// Called when the user finishes dragging the Light.
    func didMove() {
        app.lightDidChange(self)
    }

    func close() {
        panel.orderOut(nil)
        panel.close()
    }

    // MARK: - persistence

    func snapshot() -> [String: Double] {
        ["x": panel.frame.origin.x, "y": panel.frame.origin.y, "d": diameter]
    }

    // MARK: - placement

    static let defaultMargin: CGFloat = 24
    /// How far a duplicate is offset from its source, so it lands visibly beside it.
    static let duplicateOffset: CGFloat = 28

    static func defaultOrigin(on screen: NSScreen, size: NSSize) -> NSPoint {
        let visible = screen.visibleFrame
        return NSPoint(x: visible.maxX - size.width - defaultMargin,
                       y: visible.maxY - size.height - defaultMargin)
    }

    /// Clamp `origin` so a panel of `size` stays fully within `screen`'s visible area.
    static func clamped(origin: NSPoint, size: NSSize, on screen: NSScreen) -> NSPoint {
        let visible = screen.visibleFrame
        return NSPoint(
            x: min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - size.width)),
            y: min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - size.height))
        )
    }

    /// Where a duplicate of this Light goes on `screen`, and at which Lamp Diameter.
    ///
    /// `remembered` is the Last Placement of that display. The duplicate takes that position and
    /// size. One exception: on the screen of this Light, when a Light already sits at the
    /// remembered position, the duplicate goes down-and-right of this Light at the size of this
    /// Light. With no Last Placement, the duplicate goes beside this Light on the same screen, or
    /// to the default position on another screen. The position moves along the diagonal until
    /// it is not exactly on top of an existing Light.
    func duplicatePlacement(on screen: NSScreen,
                            remembered: (origin: NSPoint, diameter: CGFloat)?,
                            avoiding taken: [NSRect]) -> (origin: NSPoint, diameter: CGFloat) {
        func isTaken(_ origin: NSPoint) -> Bool {
            taken.contains { abs($0.minX - origin.x) < 4 && abs($0.minY - origin.y) < 4 }
        }
        let sameScreen = screen == self.screen

        var diameter = self.diameter
        var candidate = sameScreen
            ? NSPoint(x: frame.minX + Light.duplicateOffset, y: frame.minY - Light.duplicateOffset)
            : Light.defaultOrigin(on: screen, size: LampMetrics.panelSize(diameter: diameter))

        if let remembered {
            let rememberedDiameter = LampMetrics.clamp(remembered.diameter)
            let spot = Light.clamped(origin: remembered.origin,
                                     size: LampMetrics.panelSize(diameter: rememberedDiameter),
                                     on: screen)
            if !(sameScreen && isTaken(spot)) {
                diameter = rememberedDiameter
                candidate = spot
            }
        }

        let size = LampMetrics.panelSize(diameter: diameter)
        for _ in 0..<12 {
            let clamped = Light.clamped(origin: candidate, size: size, on: screen)
            if !isTaken(clamped) { return (clamped, diameter) }
            candidate = NSPoint(x: clamped.x - Light.duplicateOffset,
                                y: clamped.y - Light.duplicateOffset)
        }
        return (Light.clamped(origin: candidate, size: size, on: screen), diameter)
    }
}

extension NSScreen {
    /// The connected screen with this display id, if there is one.
    static func with(displayKey: String) -> NSScreen? {
        screens.first { $0.displayKey == displayKey }
    }

    /// An id for this display that stays the same across launches and reconnects: the display
    /// UUID from Core Graphics. nil when the system gives none.
    var displayKey: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// The bounds of this display in Core Graphics display coordinates (origin at the top left
    /// of the main display), the coordinates of the WindowServer window list.
    var displayBounds: CGRect? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDisplayBounds($0.uint32Value) }
    }
}
