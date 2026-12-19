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

  @MainActor private static func hit(at point: CGPoint, below panel: NSWindow?) -> WindowHit? {
    guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
    var below = panel?.windowNumber ?? 0
    var visited = Set<Int>()
    while below >= 0 {
      let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: below)
      guard number > 0, visited.insert(number).inserted, let id = CGWindowID(exactly: number)
      else { return nil }
      below = number
      let rows =
        CGWindowListCopyWindowInfo(
          [.optionIncludingWindow, .excludeDesktopElements], id) as? [[String: Any]]
      if let row = rows?.first, let hit = read(row, top: top), hit.frame.contains(point) {
        return hit
      }
    }
    return nil
  }
}
