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

  // Direct captures and live recording follow the actual mouse hit stack.
  @MainActor static func pick(at point: CGPoint, below panel: NSWindow? = nil) -> WindowHit? {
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

// A frozen display needs a matching front-to-back list. No WindowServer
// queries during movement, mouse-down or Return can change this ordering.
struct FrozenWindows {
  let ordered: [WindowHit]

  @MainActor static func capture(underPointer: WindowHit?) -> FrozenWindows {
    let screens = NSScreen.screens.map(\.frame)
    guard let top = screens.first?.maxY,
      let rows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]]
    else { return FrozenWindows(ordered: [underPointer].compactMap { $0 }) }

    var windows: [WindowHit] = []
    var previous = 0
    for row in rows {
      guard let number = row[kCGWindowNumber as String] as? Int else { continue }
      defer { previous = number }
      guard let hit = WindowHit.read(row, top: top) else { continue }
      // Probe directly below the preceding row so overlapping windows don't
      // mask each other. A click-through overlay fails both native hit tests.
      let acceptsMouse = screens.contains { screen in
        let part = screen.intersection(hit.frame)
        guard !part.isEmpty else { return false }
        let center = CGPoint(x: part.midX, y: part.midY)
        let title = CGPoint(x: part.midX, y: part.maxY - min(12, part.height / 4))
        return NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: previous) == number
          || NSWindow.windowNumber(at: title, belowWindowWithWindowNumber: previous) == number
      }
      if acceptsMouse || hit.id == underPointer?.id { windows.append(hit) }
    }
    return FrozenWindows(ordered: windows)
  }

  func pick(at point: CGPoint, keeping previous: WindowHit?) -> WindowHit? {
    let next = ordered.first { $0.frame.contains(point) }
    guard let previous, previous.id != next?.id else { return next }
    // A two-point band on either side of a shared edge absorbs trackpad
    // jitter. A deliberate crossing or a jump to another window is immediate.
    let band: CGFloat = 2
    if !previous.frame.contains(point) {
      return previous.frame.insetBy(dx: -band, dy: -band).contains(point) ? previous : next
    }
    if let next, !next.frame.insetBy(dx: band, dy: band).contains(point) { return previous }
    return next
  }
}
