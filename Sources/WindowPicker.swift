import AppKit

struct WindowHit: Equatable {
  let id: CGWindowID
  let frame: CGRect

  @MainActor static func pick(
    at point: CGPoint, below panel: NSWindow? = nil, keeping previous: WindowHit? = nil,
    allowSyncRefresh: Bool = false
  ) -> WindowHit? {
    let next = hit(at: point, below: panel, allowSyncRefresh: allowSyncRefresh)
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
        hit(at: nearby, below: panel, allowSyncRefresh: allowSyncRefresh) == previous
      {
        return previous
      }
    }
    return next
  }

  private struct Snapshot {
    let time: CFTimeInterval
    let ordered: [WindowHit]
    let byID: [CGWindowID: WindowHit]
  }

  @MainActor private static var cachedSnapshot = Snapshot(time: 0, ordered: [], byID: [:])
  @MainActor private static var cacheGeneration = 0
  @MainActor private static var refreshing = false
  private static let refreshQueue = DispatchQueue(
    label: "local.pinch.windowlist", qos: .userInteractive)
  private static let cacheTTL: CFTimeInterval = 0.15

  @MainActor static func invalidateCache() {
    cacheGeneration += 1
    refreshing = false
    cachedSnapshot = Snapshot(time: 0, ordered: [], byID: [:])
  }

  private static func buildSnapshot(top: CGFloat) -> Snapshot {
    let now = CACurrentMediaTime()
    guard let rows = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return Snapshot(time: now, ordered: [], byID: [:]) }
    var ordered: [WindowHit] = []
    var byID: [CGWindowID: WindowHit] = [:]
    ordered.reserveCapacity(rows.count)
    byID.reserveCapacity(rows.count)
    for row in rows {
      if let id = row[kCGWindowNumber as String] as? CGWindowID,
        let owner = row[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
        let level = row[kCGWindowLayer as String] as? Int,
        level >= 0, level < NSWindow.Level.mainMenu.rawValue,
        (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
        let bounds = row[kCGWindowBounds as String] as? NSDictionary,
        let box = CGRect(dictionaryRepresentation: bounds),
        box.width > 10, box.height > 10
      {
        let hit = WindowHit(
          id: id,
          frame: CGRect(
            x: box.minX, y: top - box.maxY, width: box.width, height: box.height))
        ordered.append(hit)
        byID[hit.id] = hit
      }
    }
    return Snapshot(time: now, ordered: ordered, byID: byID)
  }

  @MainActor private static func refreshInBackground() {
    guard !refreshing, let top = NSScreen.screens.first?.frame.maxY else { return }
    refreshing = true
    let token = cacheGeneration
    refreshQueue.async {
      let result = buildSnapshot(top: top)
      DispatchQueue.main.async {
        guard cacheGeneration == token else { return }
        refreshing = false
        cachedSnapshot = result
      }
    }
  }

  @MainActor private static func snapshot(forceSync: Bool = false) -> Snapshot {
    let now = CACurrentMediaTime()
    if !forceSync && !cachedSnapshot.ordered.isEmpty {
      if now - cachedSnapshot.time >= cacheTTL {
        refreshInBackground()
      }
      return cachedSnapshot
    }
    guard let top = NSScreen.screens.first?.frame.maxY else {
      return Snapshot(time: now, ordered: [], byID: [:])
    }
    let result = buildSnapshot(top: top)
    cachedSnapshot = result
    return result
  }

  @MainActor private static func hit(
    at point: CGPoint, below panel: NSWindow?, allowSyncRefresh: Bool
  ) -> WindowHit? {
    var snap = snapshot(forceSync: allowSyncRefresh && cachedSnapshot.ordered.isEmpty)
    if !allowSyncRefresh && !snap.ordered.isEmpty
      && !snap.ordered.contains(where: { $0.frame.contains(point) })
    {
      return nil
    }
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
        refreshed = true
        if allowSyncRefresh {
          snap = snapshot(forceSync: true)
          if let hit = snap.byID[id], hit.frame.contains(point) {
            return hit
          }
        } else {
          refreshInBackground()
        }
      }
    }
    return nil
  }
}
