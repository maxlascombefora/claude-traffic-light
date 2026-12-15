import CoreGraphics
import Foundation

/// Where a Light last sat on one display: its offset from the origin of the display frame, and
/// its Lamp Diameter. The offset is relative to the display, so it stays correct when the
/// display arrangement changes.
public struct LastPlacement: Equatable {
    public let offset: CGPoint
    public let diameter: Double

    public init(offset: CGPoint, diameter: Double) {
        self.offset = offset
        self.diameter = diameter
    }
}

/// The Last Placement of every display a Light has sat on, keyed by a stable display id.
/// A new Light added to a display starts from the Last Placement of that display.
public struct PlacementMemory: Equatable {
    private var byDisplay: [String: LastPlacement] = [:]

    public init() {}

    /// Read the form that `plist` writes. Entries with a missing field are dropped.
    public init(plist: Any?) {
        guard let saved = plist as? [String: [String: Double]] else { return }
        for (display, entry) in saved {
            guard let x = entry["x"], let y = entry["y"], let d = entry["d"] else { continue }
            byDisplay[display] = LastPlacement(offset: CGPoint(x: x, y: y), diameter: d)
        }
    }

    /// A property-list form for UserDefaults: display id to `{x, y, d}`.
    public var plist: [String: [String: Double]] {
        byDisplay.mapValues { ["x": Double($0.offset.x), "y": Double($0.offset.y), "d": $0.diameter] }
    }

    public func has(display: String) -> Bool {
        byDisplay[display] != nil
    }

    /// Record a Light at `origin` (screen coordinates) on the display whose frame is `displayFrame`.
    public mutating func record(display: String, origin: CGPoint, diameter: Double,
                                displayFrame: CGRect) {
        byDisplay[display] = LastPlacement(
            offset: CGPoint(x: origin.x - displayFrame.minX, y: origin.y - displayFrame.minY),
            diameter: diameter)
    }

    /// The Last Placement of `display` as a screen-coordinate origin for the present
    /// `displayFrame`. nil when no Light has sat on that display.
    public func placement(display: String, displayFrame: CGRect) -> (origin: CGPoint, diameter: Double)? {
        guard let last = byDisplay[display] else { return nil }
        return (CGPoint(x: displayFrame.minX + last.offset.x, y: displayFrame.minY + last.offset.y),
                last.diameter)
    }
}
