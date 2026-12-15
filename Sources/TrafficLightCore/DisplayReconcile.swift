import Foundation

/// What the set of Lights needs after the connected displays change.
public struct LightReconcile: Equatable {
    /// Displays that get a new Light, in the order of the connected list.
    public let add: [String]
    /// Indexes into the given Lights of the ones to close.
    public let close: [Int]

    public init(add: [String], close: [Int]) {
        self.add = add
        self.close = close
    }
}

/// Decide which displays get a Light and which Lights close, so each display I connect has a
/// Light and none stays behind for a display I disconnect.
///
/// `homes` holds the Home Display of each Light (nil when the system gave no display id).
/// `connected` lists the displays that are connected now. `previous` holds the displays that
/// were connected at the last call (empty at launch).
///
/// - A Light closes when its Home Display is no longer connected.
/// - A display gets a Light when it is newly connected and no Light has it as Home Display.
///   A display that stays connected gets none, so a Light I closed by hand stays closed.
/// - At least one Light is always left: when every Light closes and no display is new, the
///   first connected display gets one. With no connected display, nothing changes.
public func reconcileLights(homes: [String?], connected: [String],
                            previous: Set<String>) -> LightReconcile {
    guard !connected.isEmpty else { return LightReconcile(add: [], close: []) }
    let present = Set(connected)
    let close = homes.indices.filter { index in
        homes[index].map { !present.contains($0) } ?? false
    }
    let homed = Set(homes.compactMap { $0 })
    var add: [String] = []
    for display in connected
    where !previous.contains(display) && !homed.contains(display) && !add.contains(display) {
        add.append(display)
    }
    if add.isEmpty && close.count == homes.count, let first = connected.first {
        add = [first]
    }
    return LightReconcile(add: add, close: close)
}
