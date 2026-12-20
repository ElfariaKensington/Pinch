import AppKit

struct WindowHit: Equatable {
  let id: CGWindowID
  let frame: CGRect

  @MainActor fileprivate static func read(_ info: [String: Any], top: CGFloat) -> WindowHit? {
    guard let id = info[kCGWindowNumber as String] as? CGWindowID,
      let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
      let level = info[kCGWindowLayer as String] as? Int,
      level >= 0, level < NSWindow.Level.mainMenu.rawValue,
      (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
      let bounds = info[kCGWindowBounds as String] as? NSDictionary,
      let box = CGRect(dictionaryRepresentation: bounds),
      box.width > 10, box.height > 10
    else { return nil }
    return WindowHit(
      id: id,
      frame: CGRect(
        x: box.minX, y: top - box.maxY, width: box.width, height: box.height))
  }

  @MainActor static func pick(
    at point: CGPoint, below panel: NSWindow? = nil, keeping previous: WindowHit? = nil
  ) -> WindowHit? {
    if let previous, isUnobstructed(previous, at: point) {
      return previous
    }
    let next = hit(at: point, below: panel)
    guard let previous, next?.id != previous.id else { return next }
    // Only hold a shared edge if the previous window is still under a
    // nearby point. Never hold the old frame of a moved or closed window.
    let band: CGFloat = 2
    let edge = previous.frame.contains(point) ? next?.frame : previous.frame
    guard let edge, edge.insetBy(dx: -band, dy: -band).contains(point),
      !edge.insetBy(dx: band, dy: band).contains(point)
    else { return next }
    let probes = [CGPoint(x: band, y: 0), CGPoint(x: -band, y: 0),
      CGPoint(x: 0, y: band), CGPoint(x: 0, y: -band)]
    for offset in probes {
      let nearby = CGPoint(x: point.x + offset.x, y: point.y + offset.y)
      if previous.frame.contains(nearby), edge.contains(nearby) != edge.contains(point),
        hit(at: nearby, below: panel) == previous { return previous }
    }
    return next
  }

  private struct Snapshot {
    let time: CFTimeInterval
    let ordered: [WindowHit]
    let byID: [CGWindowID: WindowHit]
  }

  @MainActor private static var cachedSnapshot = Snapshot(time: 0, ordered: [], byID: [:])
  private static let cacheTTL: CFTimeInterval = 0.15

  @MainActor static func invalidateCache() {
    cachedSnapshot = Snapshot(time: 0, ordered: [], byID: [:])
  }

  @MainActor private static func snapshot(force: Bool = false) -> Snapshot {
    let now = CACurrentMediaTime()
    if !force && now - cachedSnapshot.time < cacheTTL && !cachedSnapshot.ordered.isEmpty {
      return cachedSnapshot
    }
    guard let top = NSScreen.screens.first?.frame.maxY,
      let rows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return Snapshot(time: now, ordered: [], byID: [:]) }
    var ordered: [WindowHit] = []
    var byID: [CGWindowID: WindowHit] = [:]
    ordered.reserveCapacity(rows.count)
    byID.reserveCapacity(rows.count)
    for row in rows {
      if let hit = read(row, top: top) {
        ordered.append(hit)
        byID[hit.id] = hit
      }
    }
    let result = Snapshot(time: now, ordered: ordered, byID: byID)
    cachedSnapshot = result
    return result
  }

  @MainActor private static func isUnobstructed(_ previous: WindowHit, at point: CGPoint) -> Bool {
    guard previous.frame.contains(point) else { return false }
    let snap = snapshot()
    guard snap.byID[previous.id] == previous else { return false }
    for entry in snap.ordered {
      if entry.id == previous.id { return true }
      if entry.frame.contains(point) { return false }
    }
    return false
  }

  @MainActor private static func hit(at point: CGPoint, below panel: NSWindow?) -> WindowHit? {
    var snap = snapshot()
    var refreshed = false
    var below = panel?.windowNumber ?? 0
    var visited = Set<Int>()
    while below >= 0 {
      let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: below)
      guard number > 0, visited.insert(number).inserted, let id = CGWindowID(exactly: number)
      else { return nil }
      below = number
      if let hit = snap.byID[id], hit.frame.contains(point) {
        return hit
      }
      if !refreshed {
        snap = snapshot(force: true)
        refreshed = true
        if let hit = snap.byID[id], hit.frame.contains(point) {
          return hit
        }
      }
    }
    return nil
  }
}
