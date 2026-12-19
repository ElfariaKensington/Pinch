import AVFoundation
import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

@main struct RecordingUI {
  // Run as a different process so the live picker must find these windows
  // underneath Pinch's input panel. The uppermost pane ignores mouse events.
  @MainActor static func windowFixture() async throws {
    let frame = NSScreen.screens[0].frame
    let box = CGRect(x: frame.midX - 210, y: frame.midY - 140, width: 340, height: 240)
    func pane(_ rect: CGRect, _ color: NSColor) -> NSWindow {
      let window = NSWindow(
        contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
      window.backgroundColor = color
      window.level = .floating
      window.orderFrontRegardless()
      return window
    }
    let rear = pane(box, .systemIndigo)
    let front = pane(box.offsetBy(dx: 120, dy: 60), .systemOrange)
    let clear = pane(box.union(front.frame), .clear)
    clear.isOpaque = false
    clear.alphaValue = 0.2
    clear.ignoresMouseEvents = true
    defer { for window in [clear, front, rear] { window.orderOut(nil) } }
    let signal = CommandLine.arguments[2]
    for _ in 0..<1200 {
      if FileManager.default.fileExists(atPath: signal) {
        front.backgroundColor = .systemBlue
        front.display()
        try await Task.sleep(for: .seconds(5))
        return
      }
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  @MainActor static func waitForPanel() async throws {
    for _ in 0..<150 {
      if NSApp.windows.contains(where: { $0.isVisible && $0 is SelectionPanel }) { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw Problem("No live selection panel.")
  }

  @MainActor static func testServiceKeys(_ delegate: App, services: [[String: Any]]) async throws {
    let bundle = "example.test"
    func name(_ action: String) -> String {
      let service = services.first { $0["NSUserData"] as? String == action }!
      let title = (service["NSMenuItem"] as! [String: String])["default"]!
      return "\(bundle) - \(title) - openPinchMode"
    }
    let fresh = ServiceBinding.configured(bundleID: bundle, services: services, status: [:])
    let defaults = Dictionary(uniqueKeysWithValues: fresh.values.map { ($0.action, $0.key) })
    let copy = cmdKey | shiftKey
    let disk = copy | controlKey
    precondition(defaults == [
      "clipboard:0": ServiceKey(code: kVK_ANSI_3, modifiers: copy),
      "clipboard:2": ServiceKey(code: kVK_ANSI_4, modifiers: copy),
      "disk:0": ServiceKey(code: kVK_ANSI_3, modifiers: disk),
      "disk:2": ServiceKey(code: kVK_ANSI_4, modifiers: disk),
    ])
    let overridden = ServiceBinding.configured(
      bundleID: bundle, services: services,
      status: [name("clipboard:1"): ["key_equivalent": "@^$3"]],
      resolve: { $0 == "3" ? kVK_ANSI_3 : nil })
    precondition(overridden.count == 4)
    precondition(overridden.values.first { $0.key == defaults["disk:0"] }?.action == "clipboard:1")
    print("Verified built-in screen and region shortcuts and custom assignment priority.")
    let region = name("clipboard:2")
    let screen = name("disk:0")
    var status: [String: [String: Any]] = [
      name("clipboard:0"): ["key_equivalent": ""],
      name("disk:2"): ["presentation_modes": ["ServicesMenu": false]],
      region: ["key_equivalent": "@^$~\u{f716}"],
      screen: ["key_equivalent": "@^$~\u{f717}"],
      name("disk:1"): ["key_equivalent": "@$4", "presentation_modes": ["ServicesMenu": false]],
      name("3"): ["key_equivalent": "a"],
      name("4"): ["key_equivalent": "@$5"],
      "\(bundle) - Old name - openPinchMode": ["key_equivalent": "@$3"],
    ]
    func bindings() -> [UInt32: ServiceBinding] {
      ServiceBinding.configured(bundleID: bundle, services: services, status: status)
    }
    let keys = delegate.hotkeys
    defer {
      keys.updateServices([:])
      keys.pressed = nil
      delegate.hide()
    }
    let first = bindings()
    precondition(first.count == 2)
    keys.updateServices(first)
    precondition(keys.services == first)
    guard let id = first.first(where: { $0.value.action == "clipboard:2" })?.key else {
      throw Problem("The clipboard region shortcut was not registered.")
    }
    precondition(first[id]?.key.code == kVK_F19)
    status[region] = ["key_equivalent": "@^$~\u{f717}"]
    status[screen] = ["key_equivalent": "@^$~\u{f716}"]
    keys.updateServices(bindings())
    precondition(keys.services.count == 2 && keys.services[id]?.key.code == kVK_F20)
    precondition(keys.services[id]?.key.modifiers == (cmdKey | controlKey | shiftKey | optionKey))
    // Send a Carbon event only to this test process, without posting global keystrokes.
    keys.pressed = { [weak delegate] id in delegate?.handleHotKey(id) }
    var event: EventRef?
    let made = CreateEvent(
      nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(),
      EventAttributes(kEventAttributeNone), &event)
    guard made == noErr, let event else { throw Problem("Could not create a hot key event") }
    defer { ReleaseEvent(event) }
    var identifier = EventHotKeyID(signature: 0x504E_4348, id: id)
    let attached = SetEventParameter(
      event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
      MemoryLayout<EventHotKeyID>.size, &identifier)
    precondition(attached == noErr)
    let dispatched = SendEventToEventTarget(event, GetApplicationEventTarget())
    precondition(dispatched == noErr)
    try await waitForPanel()
    precondition(NSApp.windows.contains {
      $0.isVisible && ($0 as? SelectionPanel)?.selection.kind == 2
    })
    precondition(!NSApp.windows.contains { $0.isVisible && $0.contentView is Toolbar })
    delegate.hide()
    keys.updateServices([:])
    precondition(keys.services.isEmpty)
    print("Verified global shortcut registration, swap, Carbon dispatch and removal.")
  }

  @MainActor static func testDestinations(_ delegate: App, directory: URL) async throws {
    let fixture = Process()
    fixture.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    let signal = directory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: signal) }
    fixture.arguments = ["--window-fixture", signal.path]
    try fixture.run()
    defer { if fixture.isRunning { fixture.terminate() } }
    var targets: [SCWindow] = []
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(50))
      let list = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      targets = list.windows.filter {
        $0.owningApplication?.processID == fixture.processIdentifier && $0.frame.width == 340
      }.sorted { $0.frame.minX < $1.frame.minX }
      if targets.count == 2 { break }
    }
    guard targets.count == 2 else { throw Problem("Test windows did not appear") }
    let rear = targets[0]
    let front = targets[1]
    let top = NSScreen.screens[0].frame.maxY
    let overlap = CGPoint(x: front.frame.minX + 45, y: top - front.frame.midY)
    let exposed = CGPoint(x: rear.frame.minX + 45, y: top - rear.frame.midY)
    func send(_ type: NSEvent.EventType, _ point: CGPoint, to panel: SelectionPanel) {
      let event = NSEvent.mouseEvent(
        with: type, location: panel.convertPoint(fromScreen: point), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
      if type == .mouseMoved && panel.selection.virtualCursor {
        panel.selection.trackMove(event)
      } else {
        panel.sendEvent(event)
      }
    }
    let board = NSPasteboard.withUniqueName()
    delegate.screenshotPasteboard = board
    let keys = ["kind", "folder", "thumbnail", "hdr", "format", "delay", "imageAction"]
    let saved = keys.map { prefs.object(forKey: $0) }
    defer {
      for (key, value) in zip(keys, saved) { prefs.set(value, forKey: key) }
      delegate.screenshotPasteboard = .general
      board.releaseGlobally()
    }
    prefs.set(directory, forKey: "folder")
    prefs.set(false, forKey: "thumbnail")
    prefs.set(false, forKey: "hdr")
    prefs.set(StillFormat.png.rawValue, forKey: "format")
    prefs.set(10, forKey: "delay")
    prefs.set(2, forKey: "kind")
    let savedMode = delegate.kind
    func assertNoToolbar() {
      precondition(!NSApp.windows.contains { $0.isVisible && $0.contentView is Toolbar })
    }
    func picker(_ id: String) async throws -> SelectionPanel {
      delegate.openPinchMode(board, userData: id, error: nil)
      try await waitForPanel()
      assertNoToolbar()
      guard let panel = NSApp.windows.compactMap({ $0 as? SelectionPanel }).first(where: {
        $0.isVisible && $0.frame.contains(overlap)
      }) else { throw Problem("No quick region picker") }
      precondition(panel.styleMask.contains(.nonactivatingPanel))
      precondition(!panel.canBecomeKey && !panel.isKeyWindow)
      precondition(panel.selection.selection.isEmpty)
      return panel
    }
    func key(_ code: Int, in panel: SelectionPanel) {
      let key = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
        context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: UInt16(code))!
      NSApp.sendEvent(key)
    }
    func drag(_ point: CGPoint, in panel: SelectionPanel) {
      let end = CGPoint(x: point.x + 60, y: point.y + 52)
      send(.leftMouseDown, point, to: panel)
      send(.leftMouseDragged, end, to: panel)
      precondition(delegate.waiting == nil && panel.isVisible)
      send(.leftMouseUp, end, to: panel)
    }
    func waitForCapture() async throws {
      assertNoToolbar()
      precondition(!NSApp.windows.contains { $0.isVisible && $0 is SelectionPanel })
      for _ in 0..<200 {
        if delegate.waiting == nil && !delegate.busy { break }
        try await Task.sleep(for: .milliseconds(25))
      }
      precondition(delegate.waiting == nil && !delegate.busy && delegate.kind == savedMode)
    }
    func screenshots() throws -> Set<URL> {
      let files = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil)
      return Set(files.filter { $0.pathExtension == "png" })
    }
    let cancel = try await picker("5")
    key(kVK_Space, in: cancel)
    precondition(cancel.selection.kind == 4)
    key(kVK_Escape, in: cancel)
    precondition(!cancel.isVisible && delegate.waiting == nil && delegate.kind == savedMode)
    for method in ["space", "window", "region", "screen"] {
      for copy in [true, false] {
        let savedAction = copy ? "open" : "copy"
        prefs.set(savedAction, forKey: "imageAction")
        let count = board.changeCount
        let before = try screenshots()
        let action = copy ? "clipboard" : "disk"
        let click = copy ? exposed : overlap
        switch method {
        case "screen":
          delegate.openPinchMode(board, userData: action + ":0", error: nil)
        case "window":
          delegate.perform(App.Shortcut(action + ":1")!, at: click)
        case "region":
          let panel = try await picker(action + ":2")
          drag(click, in: panel)
        default:
          let panel = try await picker(action + ":2")
          key(kVK_Space, in: panel)
          precondition(panel.selection.kind == 1)
          send(.mouseMoved, exposed, to: panel)
          precondition(delegate.selectedWindowID == rear.windowID, "Exposed rear window")
          // Keep the most recent event position even if AppKit's system
          // cursor is elsewhere when the old polling interval elapses.
          // Isolate this wait from real input on the test machine. A
          // timer querying the system pointer would still change the ID.
          let route = panel.selection.onHover
          panel.selection.onHover = nil
          try await Task.sleep(for: .milliseconds(230))
          panel.selection.onHover = route
          precondition(delegate.selectedWindowID == rear.windowID, "Stationary pointer")
          func edge(_ dx: CGFloat) {
            send(.mouseMoved, CGPoint(x: front.frame.minX + dx, y: overlap.y), to: panel)
          }
          for offset in [-0.25, 0.25, -0.5, 0.5] {
            edge(offset)
            precondition(delegate.selectedWindowID == rear.windowID, "Rear at shared edge")
          }
          edge(3)
          precondition(delegate.selectedWindowID == front.windowID, "Cross into front")
          for offset in [0.25, -0.25, 0.5, -0.5] {
            edge(offset)
            precondition(delegate.selectedWindowID == front.windowID, "Front at shared edge")
          }
          edge(-3)
          precondition(delegate.selectedWindowID == rear.windowID, "Cross back into rear")
          send(.mouseMoved, overlap, to: panel)
          precondition(delegate.selectedWindowID == front.windowID, "Frontmost window")
          let box = CGRect(
            x: front.frame.minX, y: top - front.frame.maxY,
            width: front.frame.width, height: front.frame.height)
          precondition(panel.selection.hovered == panel.convertFromScreen(box))
          send(.mouseMoved, copy ? overlap : exposed, to: panel)
          send(.leftMouseDown, click, to: panel)
          let chosen = copy ? rear.windowID : front.windowID
          precondition(delegate.selectedWindowID == chosen)
          try await Task.sleep(for: .milliseconds(160))
          precondition(delegate.selectedWindowID == chosen)
          send(.leftMouseUp, click, to: panel)
        }
        precondition(delegate.waiting != nil)
        try await waitForCapture()
        let files = try screenshots().subtracting(before)
        let captured: NSImage?
        if copy {
          precondition(board.changeCount != count && files.isEmpty)
          captured = NSImage(pasteboard: board)
        } else {
          precondition(board.changeCount == count && files.count == 1)
          captured = NSImage(contentsOf: files.first!)
        }
        guard let data = captured?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
          let center = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
            .usingColorSpace(.sRGB)
        else { throw Problem("Could not sample the captured image") }
        if method == "screen" {
          precondition(bitmap.pixelsWide > 340 && bitmap.pixelsHigh > 240)
        } else {
          precondition(copy ? center.blueComponent > center.redComponent : center.redComponent > center.blueComponent)
          if method == "region" {
            let scale = NSScreen.screens[0].backingScaleFactor
            print("Region", bitmap.pixelsWide, bitmap.pixelsHigh, "at", scale, "from", click)
            precondition(bitmap.pixelsWide == Int(60 * scale) && bitmap.pixelsHigh == Int(52 * scale))
          }
        }
        precondition(prefs.string(forKey: "imageAction") == savedAction)
      }
      print("Verified", method, "captures to clipboard and disk without a toolbar.")
    }
    // Check screen and region routing without recording the user's desktop.
    delegate.openPinchMode(board, userData: "3", error: nil)
    precondition(delegate.waiting != nil)
    assertNoToolbar()
    delegate.cancelTimer()
    let region = try await picker("5")
    drag(exposed, in: region)
    precondition(delegate.waiting != nil && !region.isVisible)
    delegate.cancelTimer()
    delegate.perform(App.Shortcut("4")!, at: overlap)
    precondition(delegate.waiting != nil)
    try await waitForCapture()
    guard let recording = delegate.recorder else { throw Problem("Window recording failed") }
    try await Task.sleep(for: .milliseconds(650))
    delegate.stop()
    try await waitForCapture()
    precondition(FileManager.default.fileExists(atPath: recording.destination.path))
    print("Verified direct window recording and screen and region recording dispatch.")

    // Change the source *during* the drag. Verify the visible center and
    // clipboard separately so a stale backdrop or cached export both fail.
    let live = try await picker("clipboard:2")
    let end = CGPoint(x: overlap.x + 80, y: overlap.y + 68)
    let sampleArea = CGRect(x: overlap.x + 36, y: top - overlap.y - 38, width: 8, height: 8)
    func pixel(_ image: CGImage) throws -> NSColor {
      let rep = NSBitmapImageRep(cgImage: image)
      guard let color = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB)
      else { throw Problem("Missing region pixels") }
      return color
    }
    func preview() async throws -> NSColor {
      let config = SCScreenshotConfiguration()
      config.showsCursor = false
      config.dynamicRange = .sdr
      let result = try await SCScreenshotManager.captureScreenshot(rect: sampleArea, configuration: config)
      guard let image = result.sdrImage else { throw Problem("Missing preview") }
      return try pixel(image)
    }
    send(.leftMouseDown, overlap, to: live)
    send(.leftMouseDragged, end, to: live)
    try await Task.sleep(for: .milliseconds(130))
    let start = try await preview()
    precondition(start.redComponent > start.blueComponent)
    try Data().write(to: signal)
    var changed = false
    for _ in 0..<20 {
      try await Task.sleep(for: .milliseconds(50))
      let sample = try await preview()
      if sample.blueComponent > sample.redComponent + 0.3 { changed = true; break }
    }
    precondition(changed, "Selection must show the new color during the drag")
    send(.leftMouseUp, end, to: live)
    try await waitForCapture()
    guard let image = NSImage(pasteboard: board)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    else { throw Problem("Missing live region pixels") }
    let savedPixel = try pixel(image)
    precondition(savedPixel.blueComponent > savedPixel.redComponent + 0.3)
    print("Verified live preview and final pixels after a color change during the drag.")
  }

  @MainActor static func main() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    if CommandLine.arguments.dropFirst().first == "--window-fixture" {
      try await windowFixture()
      return
    }
    let delegate = App()
    precondition(delegate.status == nil)
    prefs.set(5, forKey: "kind")
    prefs.set(false, forKey: "fullQuality")
    prefs.set(true, forKey: "compact1080")
    for hdr in [false, true] {
      prefs.set(hdr, forKey: "hdr")
      let options = delegate.options()
      let toggle = options.item(withTitle: "Full Quality") as! ActionItem
      toggle.invoke()
      let full = delegate.options()
      precondition(full.item(withTitle: "Full Quality")?.state == .on)
      precondition(full.item(withTitle: "Resolution") == nil)
      precondition(full.item(withTitle: "Microphone") != nil)
      precondition(full.item(withTitle: "Record System Audio") != nil)
      (full.item(withTitle: "Full Quality") as! ActionItem).invoke()
      precondition(
        delegate.options().item(withTitle: "Resolution")?.submenu?.item(withTitle: "Up to 1080p")?
          .state == .on)
    }
    prefs.set(false, forKey: "compact1080")
    delegate.toggle()
    delegate.toggle()
    try await Task.sleep(for: .milliseconds(350))
    precondition(!NSApp.windows.contains { $0.isVisible && $0 is SelectionPanel })
    delegate.toggle()
    try await waitForPanel()
    guard let bar = app.windows.first(where: { $0.contentView is Toolbar && $0.isVisible }) else {
      throw Problem("No toolbar after toggle")
    }
    precondition(bar.level.rawValue > NSWindow.Level.statusBar.rawValue)
    print("Toolbar level", bar.level.rawValue, "idle status", delegate.status == nil)
    guard
      let panel = app.windows.compactMap({ $0 as? SelectionPanel }).first(where: { $0.isVisible })
    else { throw Problem("No selection surface") }
    let view = panel.selection
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
      for _ in 0..<70 {
        if view.glass?.layer.isHidden == false { break }
        try await Task.sleep(for: .milliseconds(25))
      }
      precondition(view.glass?.layer.isHidden == false)
      let border = view.glass!.layer
      let strips = border.sublayers ?? []
      precondition(strips.count == 4 && strips.allSatisfy { $0.contents != nil })
      let atlas = strips[0].contents as AnyObject
      precondition(strips.allSatisfy { ($0.contents as AnyObject) === atlas })
      let center = CGPoint(x: border.bounds.midX, y: border.bounds.midY)
      for (index, strip) in strips.enumerated() {
        precondition(!strip.frame.contains(center))
        precondition(
          abs(strip.contentsRect.maxY - (1 - CGFloat(index) * strip.contentsRect.height)) < 0.0001)
        for other in strips.dropFirst(index + 1) {
          precondition(strip.frame.intersection(other.frame).isEmpty)
        }
      }
      print("Verified four synchronized edge crops and an unobstructed center.")
      let initial = view.selection
      let rim = view.layer!.sublayers!.first(where: { $0.contentsCenter.width < 1 })!
      for step in 0..<12 {
        view.selection = CGRect(x: 10 + step, y: 20, width: 170 + step * 7, height: 160 - step)
        try await Task.sleep(for: .milliseconds(12))
        let pad = SelectionOutline.padding
        precondition(rim.frame == border.frame.insetBy(dx: -pad, dy: -pad))
      }
      view.selection = CGRect(x: 0, y: 0, width: 16, height: 17)
      try await Task.sleep(for: .milliseconds(260))
      precondition(!border.isHidden && border.frame == view.selection)
      precondition(strips.allSatisfy { !$0.frame.contains(CGPoint(x: 8, y: 8)) })
      view.selection = initial
      try await Task.sleep(for: .milliseconds(230))
      precondition(border.frame == initial)
      // Drag out and back across the same text-sized distance as one gesture.
      let anchor = CGPoint(x: initial.midX, y: initial.midY)
      let direction: CGFloat = initial.maxX + 40 <= view.bounds.maxX ? 1 : -1
      func send(_ type: NSEvent.EventType, _ offset: CGFloat) {
        let point = CGPoint(x: anchor.x + direction * offset, y: anchor.y)
        panel.sendEvent(
          NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
      }
      send(.leftMouseDown, 0)
      var positions = Set<CGFloat>()
      for step in 0...80 {
        send(.leftMouseDragged, CGFloat(40 - abs(step - 40)))
        try await Task.sleep(for: .milliseconds(8))
        precondition(!border.isHidden && strips.allSatisfy { $0.contents != nil })
        let pad = SelectionOutline.padding
        precondition(rim.frame == border.frame.insetBy(dx: -pad, dy: -pad))
        positions.insert(border.frame.minX)
      }
      send(.leftMouseUp, 0)
      try await Task.sleep(for: .milliseconds(100))
      precondition(positions.count > 5 && border.frame == initial && !border.isHidden)
      print(
        "Verified uninterrupted live drag at", positions.count,
        "positions, resizes and minimum size.")
    }
    precondition(panel.ignoresMouseEvents == view.virtualCursor && !panel.isMovable)
    precondition(
      !panel.isOpaque && panel.backgroundColor!.alphaComponent < 0.01
        && (panel.ignoresMouseEvents || panel.backgroundColor!.alphaComponent > 0))
    precondition(panel.styleMask.contains(.nonactivatingPanel))
    precondition(!panel.canBecomeKey && !panel.isKeyWindow)
    precondition(bar.styleMask.contains(.nonactivatingPanel))
    precondition(!bar.canBecomeKey && !bar.isKeyWindow)
    precondition(panel.level.rawValue > NSWindow.Level.popUpMenu.rawValue)
    precondition(panel.level.rawValue < bar.level.rawValue)
    let inside = NSPoint(x: view.selection.midX, y: view.selection.midY)
    let outside = NSPoint(x: 12, y: 12)
    for p in [inside, outside] {
      precondition(panel.contentView?.hitTest(p) === view)
      let top = NSWindow.windowNumber(
        at: panel.convertPoint(toScreen: p), belowWindowWithWindowNumber: 0)
      precondition((top == panel.windowNumber) != view.virtualCursor, "Unexpected pointer routing")
    }
    let serviceInfo = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
    let plist =
      try PropertyListSerialization.propertyList(from: serviceInfo, format: nil) as! [String: Any]
    let services = plist["NSServices"] as! [[String: Any]]
    let serviceTitles = services.map { ($0["NSMenuItem"] as! [String: String])["default"]! }
    let data = services.compactMap { $0["NSUserData"] as? String }
    precondition(services.count == 9 && Set(serviceTitles).count == 9 && Set(data).count == 9)
    let targets = ["Screen", "Window", "Region"]
    for group in ["Capture to disk", "Capture to clipboard", "Record to disk"] {
      let sorted = serviceTitles.sorted()
      let rows = sorted.indices.filter { sorted[$0].hasPrefix("Pinch — " + group + " (") }
      precondition(rows.count == 3 && rows.last! - rows.first! == 2)
    }
    for mode in 0...5 {
      let ids = mode < 3 ? ["clipboard:\(mode)", "disk:\(mode)"] : [String(mode)]
      for id in ids {
        let index = data.firstIndex(of: id)!
        let shortcut = App.Shortcut(id)!
        let copy = id.hasPrefix("clipboard:")
        precondition(shortcut.mode == mode && shortcut.copy == copy)
        let group = mode >= 3 ? "Record to disk" : (copy ? "Capture to clipboard" : "Capture to disk")
        precondition(serviceTitles[index] == "Pinch — \(group) (\(targets[mode % 3]))")
      }
    }
    for invalid in ["0", "1", "2", "clipboard:3", "disk:4", "disk:", "99"] {
      precondition(App.Shortcut(invalid) == nil)
    }
    delegate.busy = true
    delegate.openPinchMode(.general, userData: "clipboard:0", error: nil)
    precondition(delegate.waiting == nil && panel.isVisible && bar.isVisible)
    delegate.busy = false
    print("Verified the nine Services and rejection of invalid and busy requests.")
    func space(_ window: NSWindow, repeatKey: Bool = false, flags: NSEvent.ModifierFlags = []) {
      let key = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: " ", charactersIgnoringModifiers: " ",
        isARepeat: repeatKey, keyCode: UInt16(kVK_Space))!
      app.sendEvent(key)
    }
    for start in 0...5 {
      delegate.kind = start
      let expected = start < 3 ? 1 : 4
      space(panel)
      precondition(delegate.kind == expected && view.kind == expected)
      space(bar, repeatKey: true)
      space(bar)
      precondition(delegate.kind == expected && panel.isVisible && delegate.waiting == nil)
    }
    print("Verified Space enters and stays in window mode for screenshots and recordings.")
    var hoverPoints: [CGPoint] = []
    view.onHover = { hoverPoints.append($0) }
    for mode in 0...5 {
      delegate.kind = mode
      let move = NSEvent.mouseEvent(
        with: .mouseMoved, location: inside, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
        context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
      if view.virtualCursor {
        let count = hoverPoints.count
        panel.sendEvent(move)
        precondition(hoverPoints.count == count, "AppKit must not override the virtual pointer")
        view.trackMove(move)
      } else {
        panel.sendEvent(move)
      }
      precondition(hoverPoints.last == inside && !panel.isOpaque && panel.ignoresMouseEvents == view.virtualCursor)
    }
    precondition(hoverPoints.count == 6)
    print("Verified live surface, foreground input and pointer routing in all six modes.")
    var commits = [CGRect]()
    view.onCommit = { commits.append($0) }
    var choices = 0
    view.onChoose = { choices += 1 }
    // Local test events only. Exercise the same window dispatch as a real drag.
    @MainActor func drag(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat, clicks: Int = 1)
    {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
        if type == .leftMouseDragged && dx == 0 && dy == 0 { continue }
        let p = type == .leftMouseDown ? NSPoint(x: x, y: y) : NSPoint(x: x + dx, y: y + dy)
        let event = NSEvent.mouseEvent(
          with: type, location: view.convert(p, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        panel.sendEvent(event)
      }
    }
    let original = CGRect(x: 100, y: 100, width: 300, height: 200)
    for mode in [5, 2] {
      delegate.kind = mode
      view.selection = original
      commits.removeAll()
      drag(200, 200, 80, 30)
      precondition(commits == [view.selection])
      let glass = view.glass!.layer
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
        for _ in 0..<40 {
          if glass.frame == view.selection { break }
          try await Task.sleep(for: .milliseconds(10))
        }
        precondition(glass.frame == view.selection)
      }
      precondition(view.selection == original.offsetBy(dx: 80, dy: 30))
      drag(220, 200, -80, -30, clicks: 2)
      precondition(view.selection == original && choices == 0)
      drag(400, 165, 30, 0)
      precondition(view.selection.width == 330)
      drag(100, 237, 20, 0)
      drag(178, 300, 0, 40)
      drag(310, 100, 0, 10)
      precondition(view.selection == CGRect(x: 120, y: 110, width: 310, height: 230))
      drag(425, 335, -12, -5)
      precondition(view.selection == CGRect(x: 120, y: 110, width: 298, height: 225))
      drag(40, 40, 75, 80)
      precondition(view.selection == CGRect(x: 40, y: 40, width: 75, height: 80))
      drag(65, 65, -90, -100)
      precondition(view.selection.origin == .zero)
      drag(35, 40, 0, 0, clicks: 2)
      precondition(choices == 1)
      choices = 0
    }
    view.onHover = { [weak view] _ in view?.hovered = original }
    for mode in [4, 1] {
      delegate.kind = mode
      drag(160, 180, 40, 30)
      precondition(delegate.kind == mode + 1 && view.selection == original.offsetBy(dx: 40, dy: 30))
      precondition(choices == 0)
      delegate.kind = mode
      drag(160, 180, 0, 0)
      precondition(choices == 1)
      choices = 0
    }
    print("Verified region move, resize, redraw, bounds, double-click drag and window detachment.")
    delegate.kind = 3
    delegate.hide()
    try await Task.sleep(for: .milliseconds(100))
    precondition(!panel.isVisible)
    precondition(view.glass?.layer.isHidden == true)
    precondition(view.glass?.layer.sublayers?.allSatisfy { $0.contents == nil } == true)
    let url = URL(fileURLWithPath: CommandLine.arguments[1])
    guard !FileManager.default.fileExists(atPath: url.path) else {
      throw Problem("Test file exists.")
    }
    let window = NSWindow(
      contentRect: .init(x: 360, y: 360, width: 1028, height: 800),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.backgroundColor = .systemIndigo
    let title = NSTextField(labelWithString: "Pinch")
    title.font = .systemFont(ofSize: 42, weight: .bold)
    title.textColor = .white
    title.sizeToFit()
    window.contentView?.addSubview(title)
    window.orderBack(nil)
    try await Task.sleep(for: .milliseconds(250))
    let screen = window.screen!
    try await testServiceKeys(delegate, services: services)
    try await testDestinations(delegate, directory: url.deletingLastPathComponent())
    let recorder = try RecordingSession(destination: url)
    guard
      try await recorder.start(
        screen: screen, region: nil, windowID: CGWindowID(window.windowNumber),
        hdr: true, audio: false, mic: nil, clicks: false)
    else {
      throw Problem("Test recording failed.")
    }
    prefs.set(true, forKey: "thumbnail")
    delegate.recorder = recorder
    delegate.showStatus(countdown: false)
    precondition(delegate.status?.button?.title == "")
    precondition(delegate.status?.button?.image != nil)
    precondition(delegate.status?.button?.action == #selector(App.statusClick))
    print("Recording with icon only.")
    for i in 0..<65 {
      title.setFrameOrigin(.init(x: 180 + i * 2, y: 170))
      try await Task.sleep(for: .milliseconds(50))
    }
    delegate.statusClick()
    try await Task.sleep(for: .milliseconds(380))
    guard let expanded = delegate.pill.panel, expanded.isVisible else {
      throw Problem("Missing recording panel")
    }
    precondition(delegate.status != nil && delegate.recorder != nil)
    print("Pill expands:", expanded.frame)
    delegate.statusClick()
    precondition(delegate.pill.panel == nil && delegate.recorder != nil)
    delegate.statusClick()
    delegate.pill.stopNow()
    precondition(delegate.status == nil && delegate.pill.panel == nil)
    for _ in 0..<160 {
      if !delegate.stopping { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    window.orderOut(nil)
    guard let thumb = delegate.thumbnail.panel, let card = thumb.contentView as? PreviewCard
    else { throw Problem("Missing thumbnail") }
    precondition(screen.frame.contains(thumb.frame) && thumb.alphaValue == 1 && thumb.isVisible)
    let titles = card.contextMenu().items.filter { !$0.isSeparatorItem }.map { $0.title }
    precondition(
      titles == [
        "Save to Desktop", "Save to Documents", "Open in Mail",
        "Open in QuickTime Player", "Open in Photos", "Show in Finder", "Delete", "Markup", "Close",
      ])
    print("Stopped, removed menu item, presented thumbnail", thumb.frame)
    card.pause(true)
    try await Task.sleep(for: .milliseconds(300))
    _ = card.accessibilityPerformPress()
    try await Task.sleep(for: .milliseconds(650))
    guard let editor = app.windows.first(where: { $0.title == "Screen Recording" && $0.isVisible })
    else { throw Problem("Movie editor missing.") }
    print("Opened the movie editor.")
    editor.close()
    try await MovieTrim.save(
      url,
      range: CMTimeRange(
        start: CMTime(seconds: 0.5, preferredTimescale: 600),
        duration: CMTime(seconds: 1.5, preferredTimescale: 600)))
    let duration = try await AVURLAsset(url: url).load(.duration)
    let trimmedTrack = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)[0]
    let description = try await trimmedTrack.load(.formatDescriptions)[0]
    let transfer = CMFormatDescriptionGetExtension(
      description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
    precondition(transfer == AVVideoTransferFunction_SMPTE_ST_2084_PQ)
    print("Trimmed HDR10 duration", duration.seconds)
    precondition(abs(duration.seconds - 1.5) < 0.1)
    let show = Task { @MainActor in await delegate.thumbnail.show(url, on: screen) }
    try await Task.sleep(for: .milliseconds(150))
    let midX = delegate.thumbnail.panel?.frame.minX
    await show.value
    guard let sliding = delegate.thumbnail.panel,
      let slidingCard = sliding.contentView as? PreviewCard
    else { throw Problem("Missing slide") }
    print("Slide", midX as Any, "to", sliding.frame.minX)
    let x = sliding.frame.minX
    slidingCard.moveSlide(90, at: 1)
    precondition(sliding.frame.minX == x + 90)
    slidingCard.finishSlide()
    precondition(delegate.thumbnail.panel == nil)
    try await Task.sleep(for: .milliseconds(420))
    precondition(!sliding.isVisible)
    await delegate.thumbnail.show(url, on: screen)
    try await Task.sleep(for: .seconds(5.7))
    precondition(delegate.thumbnail.panel == nil)
    precondition(delegate.status == nil)
    print("Verified timeout and idle status.")
  }
}
