import AVFoundation
import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

extension NSScreen {
  var displayID: CGDirectDisplayID {
    (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
  }
}

// Keep the whole drag on the selection surface without activating Pinch.
final class SelectionPanel: FloatingPanel {
  let selection: SelectionView

  init(frame: CGRect, activates: Bool = false) {
    let bounds = CGRect(origin: .zero, size: frame.size)
    selection = SelectionView(frame: bounds)
    super.init(frame, activates: activates)
    ignoresMouseEvents = false
    isMovable = false
    isMovableByWindowBackground = false
    level = .init(rawValue: NSWindow.Level.screenSaver.rawValue - 2)
    // The clear center is visual only. Keep a continuous hit surface across the
    // display, independent of the moving mask, including when the mask is hidden.
    isOpaque = false
    backgroundColor = NSColor.black.withAlphaComponent(0.001)
    let host = NSView(frame: bounds)
    host.wantsLayer = true
    host.layer?.preferredDynamicRange = .high
    host.addSubview(selection)
    contentView = host
  }

  override func sendEvent(_ event: NSEvent) {
    let view = selection
    switch event.type {
    case .mouseMoved: view.mouseMoved(with: event)
    case .cursorUpdate: view.cursorUpdate(with: event)
    case .leftMouseDown: view.mouseDown(with: event)
    case .leftMouseDragged: view.mouseDragged(with: event)
    case .leftMouseUp: view.mouseUp(with: event)
    case .scrollWheel, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
      .otherMouseDown, .otherMouseUp, .otherMouseDragged, .magnify, .rotate, .swipe,
      .smartMagnify, .pressure, .quickLook, .beginGesture, .endGesture, .gesture:
      break
    default: super.sendEvent(event)
    }
  }
}

@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32

@_silgen_name("CGSSetConnectionProperty")
private func CGSSetConnectionProperty(
  _ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef
) -> Int32

private func enableBackgroundCursor() {
  let cid = CGSMainConnectionID()
  _ = CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
}

// When System & App Protection Override (Accessibility) is granted, freeze and
// hide the real OS cursor at its starting position and render a virtual cursor
// for selection. Swallow pointer events before WindowServer delivers them to
// underlying apps so hovered controls, tooltips, and NSMenu highlights stay
// untouched, then warp, unfreeze, and reveal the OS cursor at the virtual
// cursor's position when ending.
@MainActor private final class PointerTap {
  private var tap: CFMachPort?
  private var source: CFRunLoopSource?
  private weak var activePanel: SelectionPanel?
  private var position = CGPoint.zero
  private var displays: [CGRect] = []
  private var handoffTimeout: Task<Void, Never>?
  private var systemCursorHidden = false
  private var systemCursorFrozen = false
  var isPaused = false {
    didSet {
      if isPaused {
        releaseSystemCursor(warp: true)
      }
    }
  }
  var panels: () -> [SelectionPanel] = { [] }
  var excludedFrame: () -> CGRect? = { nil }

  func setSystemCursorHidden(_ hidden: Bool) {
    guard hidden != systemCursorHidden else { return }
    systemCursorHidden = hidden
    if hidden {
      CGDisplayHideCursor(CGMainDisplayID())
    } else {
      CGDisplayShowCursor(CGMainDisplayID())
    }
  }

  func setSystemCursorFrozen(_ frozen: Bool) {
    guard frozen != systemCursorFrozen else { return }
    systemCursorFrozen = frozen
    CGAssociateMouseAndMouseCursorPosition(frozen ? 0 : 1)
  }

  private func releaseSystemCursor(warp: Bool) {
    for p in panels() { p.selection.hideVirtualCursor() }
    if systemCursorFrozen {
      if warp { CGWarpMouseCursorPosition(position) }
      setSystemCursorFrozen(false)
    }
    setSystemCursorHidden(false)
  }

  @discardableResult
  func start() -> Bool {
    finishCapture()
    if tap != nil { return true }
    guard AXIsProcessTrusted() else { return false }
    let types: [CGEventType] = [
      .mouseMoved,
      .leftMouseDown, .leftMouseDragged, .leftMouseUp,
      .rightMouseDown, .rightMouseDragged, .rightMouseUp,
      .otherMouseDown, .otherMouseDragged, .otherMouseUp,
      .scrollWheel,
    ]
    let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
        eventsOfInterest: mask,
        callback: { _, type, event, info in
          guard let info else { return Unmanaged.passUnretained(event) }
          let me = Unmanaged<PointerTap>.fromOpaque(info).takeUnretainedValue()
          return MainActor.assumeIsolated {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
              if let port = me.tap { CGEvent.tapEnable(tap: port, enable: true) }
              return Unmanaged.passUnretained(event)
            }
            return me.consume(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
          }
        },
        userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return false }
    let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
    tap = port
    source = runLoopSource
    position = CGEvent(source: nil)?.location ?? .zero
    displays = NSScreen.screens.map { CGDisplayBounds($0.displayID) }
    setSystemCursorFrozen(true)
    setSystemCursorHidden(true)
    return true
  }

  func finishCapture() {
    if handoffTimeout != nil { stop() }
  }

  func stop(afterExposure: Bool = false) {
    activePanel = nil
    for p in panels() { p.selection.hideVirtualCursor() }
    // Keep the original cursor frozen and hidden at its starting point while
    // ScreenCaptureKit samples the live desktop. Bound the wait if capture stalls.
    if afterExposure, systemCursorFrozen {
      handoffTimeout = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        self?.finishCapture()
      }
      return
    }
    handoffTimeout?.cancel()
    handoffTimeout = nil
    if let port = tap {
      CGEvent.tapEnable(tap: port, enable: false)
      CFMachPortInvalidate(port)
    }
    if let runLoopSource = source {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
    }
    tap = nil
    source = nil
    releaseSystemCursor(warp: true)
  }

  deinit {
    if systemCursorFrozen { CGAssociateMouseAndMouseCursorPosition(1) }
    if systemCursorHidden { CGDisplayShowCursor(CGMainDisplayID()) }
    if let port = tap { CFMachPortInvalidate(port) }
  }

  private func selectionPoint(_ event: CGEvent) -> CGPoint {
    let actual = event.location
    guard systemCursorFrozen else {
      position = actual
      return position
    }
    guard event.type == .mouseMoved || event.type == .leftMouseDragged else {
      return position
    }
    if event.getIntegerValueField(.eventSourceUnixProcessID) != 0 {
      position = actual
    } else {
      let dx = event.getDoubleValueField(.mouseEventDeltaX)
      let dy = event.getDoubleValueField(.mouseEventDeltaY)
      guard dx != 0 || dy != 0 else { return position }
      let proposed = CGPoint(x: position.x + dx, y: position.y + dy)
      if displays.contains(where: { $0.contains(proposed) }) {
        position = proposed
      } else if let screen = displays.first(where: { $0.contains(position) }) {
        position = CGPoint(
          x: min(screen.maxX - 0.5, max(screen.minX, proposed.x)),
          y: min(screen.maxY - 0.5, max(screen.minY, proposed.y)))
      }
    }
    return position
  }

  private func consume(type: CGEventType, event: CGEvent) -> Bool {
    guard !isPaused else { return false }
    let point = selectionPoint(event)
    if handoffTimeout != nil {
      // Keep tracking virtual motion until the live frame arrives. A new click
      // immediately hands off the OS cursor at the current position.
      if type == .mouseMoved { return true }
      event.location = point
      finishCapture()
      return false
    }
    guard let primary = NSScreen.screens.first else { return false }
    let screenPoint = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
    let overToolbar = excludedFrame()?.contains(screenPoint) == true

    switch type {
    case .mouseMoved:
      if overToolbar && activePanel == nil {
        let wasFrozen = systemCursorFrozen
        releaseSystemCursor(warp: true)
        NSCursor.arrow.set()
        return wasFrozen
      }
      let all = panels()
      guard let panel = all.first(where: { $0.frame.contains(screenPoint) }) ?? all.first else {
        return false
      }
      setSystemCursorFrozen(true)
      setSystemCursorHidden(true)
      for p in all where p !== panel { p.selection.hideVirtualCursor() }
      dispatch(.mouseMoved, at: screenPoint, to: panel, from: event)
      return true
    case .leftMouseDown:
      if overToolbar {
        activePanel = nil
        if systemCursorFrozen {
          releaseSystemCursor(warp: true)
          event.location = point
        }
        return false
      }
      let all = panels()
      guard let panel = all.first(where: { $0.frame.contains(screenPoint) }) ?? all.first else {
        return false
      }
      setSystemCursorFrozen(true)
      setSystemCursorHidden(true)
      activePanel = panel
      dispatch(.leftMouseDown, at: screenPoint, to: panel, from: event)
      return true
    case .leftMouseDragged:
      guard let panel = activePanel else { return false }
      setSystemCursorFrozen(true)
      setSystemCursorHidden(true)
      dispatch(.leftMouseDragged, at: screenPoint, to: panel, from: event)
      return true
    case .leftMouseUp:
      guard let panel = activePanel else { return false }
      activePanel = nil
      dispatch(.leftMouseUp, at: screenPoint, to: panel, from: event)
      return true
    default:
      return !overToolbar || activePanel != nil
    }
  }

  private func dispatch(
    _ kind: NSEvent.EventType, at screenPoint: CGPoint, to panel: SelectionPanel,
    from event: CGEvent
  ) {
    var flags: NSEvent.ModifierFlags = []
    if event.flags.contains(.maskShift) { flags.insert(.shift) }
    if event.flags.contains(.maskControl) { flags.insert(.control) }
    if event.flags.contains(.maskAlternate) { flags.insert(.option) }
    if event.flags.contains(.maskCommand) { flags.insert(.command) }
    let clicks =
      kind == .mouseMoved ? 0 : max(1, Int(event.getIntegerValueField(.mouseEventClickState)))
    let local = panel.convertPoint(fromScreen: screenPoint)
    guard
      let nsEvent = NSEvent.mouseEvent(
        with: kind, location: local, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
        context: nil, eventNumber: Int(event.getIntegerValueField(.mouseEventNumber)),
        clickCount: clicks, pressure: (kind == .leftMouseDown || kind == .leftMouseDragged) ? 1 : 0)
    else { return }
    if kind == .mouseMoved {
      panel.selection.trackMove(nsEvent)
    } else {
      panel.sendEvent(nsEvent)
    }
  }
}

private final class Surface {
  let screen: NSScreen
  let panel: SelectionPanel
  let view: SelectionView
  @MainActor init(_ screen: NSScreen, activates: Bool = false) {
    self.screen = screen
    panel = SelectionPanel(frame: screen.frame, activates: activates)
    view = panel.selection
  }
}

@MainActor final class App: NSObject, NSApplicationDelegate {
  let hotkeys = HotKeys()
  private(set) var status: NSStatusItem?
  let thumbnail = Thumbnail()
  let pill = RecordingPill()
  private var surfaces = [Surface]()
  private var current: Surface?
  private var bar: Toolbar?
  private var barWindow: FloatingPanel?
  private var windowTracking: Task<Void, Never>?
  private var lastPointer: CGPoint?
  private var hoveredWindow: WindowHit?
  private var measuringWindow: Task<Void, Never>?
  private var prewarmingContours: Task<Void, Never>?
  private var shareableWindows: [CGWindowID: SCWindow] = [:]
  private var contours: [CGWindowID: (size: CGSize, contour: WindowContour)] = [:]
  private var monitor: Any?
  private let pointerTap = PointerTap()
  private var optionsMenuOpen = false
  var selectedWindowID: CGWindowID? { hoveredWindow?.id }
  var recorder: RecordingSession?
  var waiting: Task<Void, Never>?
  var busy = false
  private var shortcutRefresh: Timer?
  private var bound = false
  var stopping = false
  // A Service owns its target and output. Keep the toolbar's last mode intact.
  struct Shortcut {
    var mode: Int
    let copy: Bool

    init?(_ value: String?) {
      guard let value else { return nil }
      let fields = value.split(separator: ":", omittingEmptySubsequences: false)
      guard let target = fields.last, target.count == 1, let number = Int(target) else { return nil }
      switch (fields.count, number) {
      case (1, 3...5): copy = false
      case (2, 0...2) where fields[0] == "clipboard" || fields[0] == "disk":
        copy = fields[0] == "clipboard"
      default: return nil
      }
      mode = number
    }
  }

  private var selectionShortcut: Shortcut?
  var screenshotPasteboard = NSPasteboard.general

  var kind: Int {
    get { selectionShortcut?.mode ?? prefs.integer(forKey: "kind") }
    set {
      if selectionShortcut != nil {
        selectionShortcut?.mode = newValue
      } else {
        prefs.set(newValue, forKey: "kind")
      }
      refresh()
    }
  }
  var isVideo: Bool { kind >= 3 }
  var hdr: Bool { prefs.bool(forKey: "hdr") }
  var format: StillFormat {
    hdr ? .heic : StillFormat(rawValue: prefs.integer(forKey: "format")) ?? .heic
  }
  var folder: URL {
    prefs.url(forKey: "folder")
      ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
  }
  var command: String { isVideo ? "movieAction" : "imageAction" }

  // Services menu handling depends on the foreground app. Also bind the
  // user's enabled assignments directly while Pinch is running.
  private func refreshShortcuts() {
    if !bound {
      bound = hotkeys.bind(1, kVK_ANSI_5, cmdKey | shiftKey, exclusive: true)
      prefs.set(bound ? getpid() : 0, forKey: "boundPID")
    }
    guard let bundleID = Bundle.main.bundleIdentifier,
      let services = Bundle.main.infoDictionary?["NSServices"] as? [[String: Any]]
    else { return }
    let settings = prefs.persistentDomain(forName: "pbs")?["NSServicesStatus"]
    let bindings = ServiceBinding.configured(
      bundleID: bundleID, services: services, status: settings as? [String: [String: Any]] ?? [:])
    hotkeys.updateServices(bindings)
  }

  func handleHotKey(_ id: UInt32) {
    switch id {
    case 1: toggle()
    case 2: stop()
    case let id where Self.pickerKeys[id] != nil:
      guard NSApp.modalWindow == nil, let key = Self.pickerKeys[id] else {
        return
      }
      if !surfaces.isEmpty {
        handlePickerKey(key.code, shift: key.modifiers == shiftKey)
      }
    case let id where Self.toolbarKeys[id] != nil:
      guard !surfaces.isEmpty, selectionShortcut == nil, NSApp.modalWindow == nil,
        let key = Self.toolbarKeys[id]
      else { return }
      if key.code == kVK_ANSI_Q && key.modifiers == cmdKey {
        hide()
        NSApp.terminate(nil)
      } else {
        handlePickerKey(key.code, shift: key.modifiers == shiftKey)
      }
    default:
      guard let binding = hotkeys.services[id], let shortcut = Shortcut(binding.action) else { return }
      perform(shortcut, at: NSEvent.mouseLocation)
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    enableBackgroundCursor()
    prefs.register(defaults: [
      "hdr": true, "kind": 5, "remember": true,
      "thumbnail": true,
    ])
    hotkeys.pressed = { [weak self] id in self?.handleHotKey(id) }
    NSApp.servicesProvider = self
    refreshShortcuts()
    // The Services preferences belong to a different process. Recheck for
    // edits and keyboard layout changes, and retry keys that were occupied.
    shortcutRefresh = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      DispatchQueue.main.async { self?.refreshShortcuts() }
    }
    shortcutRefresh?.tolerance = 0.25
    prefs.set(CGPreflightScreenCaptureAccess(), forKey: "screenAccessAtLaunch")
    prefs.synchronize()
    idle()
    for event in [
      NSWorkspace.activeSpaceDidChangeNotification,
      NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
    ] {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(dismissSelection), name: event, object: nil)
    }
    let normalLaunch =
      notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
    if normalLaunch && !CommandLine.arguments.contains("--background") { toggle() }
  }

  func applicationWillTerminate(_ notification: Notification) {
    shortcutRefresh?.invalidate()
    hide()
  }

  @objc(openPinchMode:userData:error:)
  func openPinchMode(
    _ pasteboard: NSPasteboard, userData: String?,
    error: AutoreleasingUnsafeMutablePointer<NSString?>?
  ) {
    guard let shortcut = Shortcut(userData) else { return }
    perform(shortcut, at: NSEvent.mouseLocation, error: error)
  }

  func perform(
    _ shortcut: Shortcut, at point: CGPoint,
    error: AutoreleasingUnsafeMutablePointer<NSString?>? = nil
  ) {
    guard recorder == nil, waiting == nil, !busy, !stopping, NSApp.modalWindow == nil else {
      return
    }
    if shortcut.mode % 3 == 2 {
      show(shortcut: shortcut)
      return
    }
    guard canCapture(), let screen = NSScreen.screens.first(where: { $0.frame.contains(point) })
    else { return }
    var windowID: CGWindowID?
    if shortcut.mode % 3 == 1 {
      guard let hit = WindowHit.pick(at: point) else {
        error?.pointee = "Move the pointer over a window and try again."
        NSSound.beep()
        return
      }
      windowID = hit.id
    }
    thumbnail.close()
    startCapture(screen: screen, region: nil, windowID: windowID, shortcut: shortcut)
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    guard NSApp.modalWindow == nil else { return false }
    if recorder == nil && waiting == nil && !busy && surfaces.isEmpty { show() }
    return true
  }
  func applicationDidChangeScreenParameters(_ notification: Notification) {
    guard !surfaces.isEmpty else { return }
    let screens = NSScreen.screens
    if screens.count != surfaces.count || zip(screens, surfaces).contains(where: {
      $0.displayID != $1.screen.displayID || $0.frame != $1.panel.frame
        || $0.backingScaleFactor != $1.panel.backingScaleFactor
    }) { hide() }
  }
  @objc private func dismissSelection(_ notification: Notification) {
    if !surfaces.isEmpty { hide() }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if recorder != nil {
      stop()
      return .terminateCancel
    }
    return busy ? .terminateCancel : .terminateNow
  }
  // No menu bar item exists when idle. Allocate only for a countdown or recording.
  func idle() {
    pill.reset()
    if let status { NSStatusBar.system.removeStatusItem(status) }
    status = nil
  }

  func showStatus(countdown: Bool) {
    idle()
    let item = NSStatusBar.system.statusItem(
      withLength: countdown ? NSStatusItem.variableLength : 54)
    status = item
    guard let button = item.button else { return }
    if countdown {
      button.image = NSImage(systemSymbolName: "timer", accessibilityDescription: "Cancel Capture")
      button.imagePosition = .imageLeading
      button.setAccessibilityLabel("Cancel Capture")
      button.toolTip = "Cancel Capture"
    } else {
      pill.configure(button) { [weak self] in self?.stop() }
    }
    button.target = self
    button.action = #selector(statusClick)
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
  }

  @objc func statusClick() {
    if recorder != nil { pill.toggle() } else if waiting != nil { cancelTimer() }
  }

  func toggle() {
    if waiting != nil {
      cancelTimer()
    } else if recorder != nil {
      stop()
    } else if !NSApp.isHidden && surfaces.contains(where: {
      $0.panel.isVisible && $0.panel.isOnActiveSpace
    }) {
      hide()
    } else if !busy {
      show()
    }
  }
  private func monitorSelectionKeys() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, !self.surfaces.isEmpty, NSApp.modalWindow == nil else {
        return event
      }
      if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
        event.keyCode == kVK_ANSI_Q
      {
        self.hide()
        NSApp.terminate(nil)
        return nil
      }
      let flags = event.modifierFlags
      if event.keyCode == kVK_Space,
        event.isARepeat || !flags.intersection([.command, .control, .option, .shift]).isEmpty
      { return event.isARepeat ? nil : event }
      return self.handlePickerKey(Int(event.keyCode), shift: flags.contains(.shift)) ? nil : event
    }
  }

  // Only reserve picker controls while the foreground app keeps keyboard focus.
  private static let pickerKeys: [UInt32: ServiceKey] = {
    let arrows = [kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow]
    let plain = [kVK_Escape, kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter] + arrows
    let keys = plain.map { ServiceKey(code: $0, modifiers: 0) }
      + arrows.map { ServiceKey(code: $0, modifiers: shiftKey) }
    return Dictionary(uniqueKeysWithValues: keys.enumerated().map { (UInt32(100 + $0.offset), $0.element) })
  }()

  private static let toolbarKeys: [UInt32: ServiceKey] = [
    200: ServiceKey(code: kVK_Tab, modifiers: 0),
    201: ServiceKey(code: kVK_Tab, modifiers: shiftKey),
    202: ServiceKey(code: kVK_ANSI_Q, modifiers: cmdKey),
  ]

  private func bindSelectionKeys() {
    for (id, key) in Self.pickerKeys {
      hotkeys.bind(id, key.code, key.modifiers)
    }
    if selectionShortcut == nil {
      for (id, key) in Self.toolbarKeys {
        hotkeys.bind(id, key.code, key.modifiers)
      }
    }
  }

  private func releaseSelectionKeys() {
    for id in Self.pickerKeys.keys { hotkeys.release(id) }
    for id in Self.toolbarKeys.keys { hotkeys.release(id) }
  }

  private func setOptionsMenuOpen(_ open: Bool) {
    optionsMenuOpen = open
    pointerTap.isPaused = open
    if open {
      releaseSelectionKeys()
    } else if !surfaces.isEmpty {
      bindSelectionKeys()
    }
  }

  @discardableResult
  private func handlePickerKey(_ code: Int, shift: Bool) -> Bool {
    let step: CGFloat = shift ? 10 : 1
    switch code {
    case kVK_Escape: hide()
    case kVK_Return, kVK_ANSI_KeypadEnter:
      // Confirm exactly the window shown by the last pointer event.
      begin()
    case kVK_Space:
      if kind % 3 != 1 { kind = isVideo ? 4 : 1 }
    case kVK_LeftArrow: current?.view.nudge(dx: -step, dy: 0)
    case kVK_RightArrow: current?.view.nudge(dx: step, dy: 0)
    case kVK_DownArrow: current?.view.nudge(dx: 0, dy: -step)
    case kVK_UpArrow: current?.view.nudge(dx: 0, dy: step)
    case kVK_Tab where selectionShortcut == nil:
      kind = (kind + (shift ? 5 : 1)) % 6
    default: return false
    }
    return true
  }

  func show(shortcut: Shortcut? = nil) {
    if !surfaces.isEmpty { hide() }
    guard canCapture() else { return }
    if NSApp.isHidden { NSApp.unhideWithoutActivation() }
    guard
      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
        ?? NSScreen.main
    else { return }
    selectionShortcut = shortcut
    thumbnail.close()
    lastPointer = NSEvent.mouseLocation
    enableBackgroundCursor()
    pointerTap.panels = { [weak self] in self?.surfaces.map(\.panel) ?? [] }
    pointerTap.excludedFrame = { [weak self] in self?.barWindow?.frame }
    pointerTap.isPaused = false
    let tapActive = pointerTap.start()
    for s in NSScreen.screens {
      let layer = Surface(s, activates: false)
      layer.panel.ignoresMouseEvents = tapActive
      if tapActive { layer.panel.backgroundColor = .clear }
      let view = layer.view
      view.virtualCursor = tapActive
      let saved = NSRectFromString(prefs.string(forKey: "region.\(s.displayID)") ?? "")
      let bounds = view.bounds
      view.captureOnRelease = shortcut != nil
      if shortcut != nil {
        view.selection = .zero
      } else if prefs.bool(forKey: "remember"), saved.width >= 16, saved.height >= 16,
        bounds.contains(saved)
      {
        view.selection = saved
      } else {
        view.selection = bounds.insetBy(dx: bounds.width * 0.20, dy: bounds.height * 0.21).integral
      }
      view.onChange = { [weak self, weak layer] _ in self?.current = layer }
      view.onCommit = { [weak layer] rect in
        guard let layer else { return }
        if shortcut == nil && prefs.bool(forKey: "remember"), rect.width >= 16, rect.height >= 16 {
          prefs.set(NSStringFromRect(rect), forKey: "region.\(layer.screen.displayID)")
        }
      }
      view.onDetach = { [weak self, weak layer] in
        guard let self, let layer else { return }
        self.current = layer
        self.kind = self.isVideo ? 5 : 2
      }
      view.onHover = { [weak self, weak layer] point in
        guard let self, let layer else { return }
        let location = layer.panel.convertPoint(toScreen: point)
        self.lastPointer = location
        if self.kind % 3 == 1 { self.hover(at: location, on: layer) }
      }
      view.onChoose = { [weak self, weak layer] in
        guard let self, let layer else { return }
        self.current = layer
        self.begin()
      }
      surfaces.append(layer)
      if s == screen { current = layer }
      layer.panel.orderFrontRegardless()
      view.glass?.attach(to: s)
    }
    monitorSelectionKeys()
    if shortcut == nil {
      showToolbar(on: screen)
    }
    bindSelectionKeys()
    refresh()
    current?.view.refreshCursor()
  }

  private func showToolbar(on screen: NSScreen) {
    let toolbar = Toolbar(kind: kind, hdr: hdr)
    toolbar.run = { [weak self] in self?.begin() }
    toolbar.dismiss = { [weak self] in self?.hide() }
    toolbar.choose = { [weak self] in self?.kind = $0 }
    toolbar.menuProvider = { [weak self] in self?.options() ?? NSMenu() }
    toolbar.onMenuOpen = { [weak self] open in self?.setOptionsMenuOpen(open) }
    bar = toolbar
    let size = toolbar.frame.size
    let y = max(screen.frame.minY + 36, screen.visibleFrame.minY + 40)
    let rect = CGRect(
      x: (screen.frame.midX - size.width / 2).rounded(), y: y, width: size.width,
      height: size.height)
    let panel = FloatingPanel(rect, shadow: true, activates: false)
    panel.level = .screenSaver
    panel.contentView = toolbar
    panel.isMovableByWindowBackground = true
    barWindow = panel
    panel.orderFrontRegardless()
  }

  func refresh() {
    bar?.update(kind, hdr)
    for layer in surfaces {
      layer.view.kind = kind
    }
    guard kind % 3 == 1 else {
      stopWindowTracking()
      return
    }
    updateHover()
    prewarmContours()
    // Follow moving windows even when the pointer is stationary. Reuse the
    // last event location so polling never fights the virtual cursor.
    if windowTracking == nil {
      windowTracking = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
          guard let self else { return }
          self.updateHover()
        }
      }
    }
  }

  private func stopWindowTracking() {
    windowTracking?.cancel()
    windowTracking = nil
    prewarmingContours?.cancel()
    prewarmingContours = nil
    shareableWindows.removeAll()
    hoveredWindow = nil
    measuringWindow?.cancel()
    measuringWindow = nil
    for surface in surfaces { surface.view.setWindow(nil, contour: nil) }
  }

  private func prewarmContours() {
    guard prewarmingContours == nil else { return }
    let pid = getpid()
    let maxLevel = NSWindow.Level.mainMenu.rawValue
    prewarmingContours = Task { [weak self] in
      guard let list = try? await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: true), !Task.isCancelled, let self
      else { return }
      let eligible = list.windows.filter {
        $0.owningApplication?.processID != pid
          && $0.windowLayer >= 0 && $0.windowLayer < maxLevel
          && $0.frame.width > 10 && $0.frame.height > 10
      }
      for win in eligible { self.shareableWindows[win.windowID] = win }
      let toMeasure = eligible.filter { win in
        self.contours[win.windowID]?.size != win.frame.size
      }
      await withTaskGroup(of: (CGWindowID, CGSize, WindowContour?).self) { group in
        for win in toMeasure.prefix(12) {
          group.addTask {
            let contour = try? await WindowContour.measure(window: win)
            return (win.windowID, win.frame.size, contour)
          }
        }
        for await (id, size, contour) in group {
          guard !Task.isCancelled else { break }
          guard let contour else { continue }
          self.contours[id] = (size, contour)
          if let hovered = self.hoveredWindow, hovered.id == id, hovered.frame.size == size {
            self.showWindow(hovered, contour: contour)
          }
        }
      }
    }
  }

  private func updateHover() {
    guard kind % 3 == 1, !optionsMenuOpen, let point = lastPointer,
      barWindow?.frame.contains(point) != true,
      let layer = surfaces.first(where: { $0.screen.frame.contains(point) })
    else { return }
    hover(at: point, on: layer)
  }

  private func hover(at location: CGPoint, on layer: Surface) {
    guard !optionsMenuOpen, !surfaces.contains(where: { $0.view.trackingWindowClick }) else { return }
    let match = WindowHit.pick(at: location, below: layer.panel, keeping: hoveredWindow)
    current = layer
    guard match != hoveredWindow else { return }
    hoveredWindow = match
    measuringWindow?.cancel()
    measuringWindow = nil
    guard let match else {
      for surface in surfaces { surface.view.setWindow(nil, contour: nil) }
      return
    }
    if let cached = contours[match.id], cached.size == match.frame.size {
      showWindow(match, contour: cached.contour)
      return
    }
    showWindow(match, contour: nil, pending: true)
    let known = shareableWindows[match.id]
    measuringWindow = Task { [weak self] in
      let contour: WindowContour?
      if let known {
        contour = try? await WindowContour.measure(window: known)
      } else {
        contour = try? await WindowContour.measure(id: match.id)
      }
      guard !Task.isCancelled, let self, self.hoveredWindow == match else { return }
      if let contour {
        if self.contours.count > 64 { self.contours.removeAll() }
        self.contours[match.id] = (match.frame.size, contour)
      }
      self.showWindow(match, contour: contour)
    }
  }

  private func showWindow(_ hit: WindowHit, contour: WindowContour?, pending: Bool = false) {
    for surface in surfaces {
      surface.view.setWindow(
        surface.panel.convertFromScreen(hit.frame), contour: contour, pending: pending)
    }
  }

  func hide(afterExposure: Bool = false) {
    WindowHit.invalidateCache()
    lastPointer = nil
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    pointerTap.stop(afterExposure: afterExposure)
    optionsMenuOpen = false
    releaseSelectionKeys()
    selectionShortcut = nil
    stopWindowTracking()
    barWindow?.orderOut(nil)
    barWindow = nil
    bar = nil
    surfaces.forEach {
      $0.view.glass?.stop()
      $0.panel.orderOut(nil)
    }
    surfaces.removeAll()
    current = nil
    NSCursor.arrow.set()
  }
  func alert(_ error: Error) {
    NSApp.activate()
    let alert = NSAlert()
    alert.messageText = "Pinch"
    alert.informativeText = error.localizedDescription
    alert.runModal()
  }
  private func canCapture() -> Bool {
    if CGPreflightScreenCaptureAccess() { return true }
    hide()
    if CGRequestScreenCaptureAccess() {
      guard CGPreflightScreenCaptureAccess() else {
        alert(Problem("Reopen Pinch to finish enabling screen access."))
        return false
      }
      prefs.set(true, forKey: "screenAccessAtLaunch")
      return true
    }
    let dialog = NSAlert()
    dialog.messageText = "Allow Pinch to capture your screen"
    dialog.informativeText =
      "In Privacy & Security → Screen & System Audio Recording, enable Pinch. Reopen Pinch if macOS asks, then press ⇧⌘5."
    dialog.addButton(withTitle: "Open System Settings")
    dialog.addButton(withTitle: "Cancel")
    NSApp.activate()
    if dialog.runModal() == .alertFirstButtonReturn {
      NSWorkspace.shared.open(
        URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
    return false
  }
  func cancelTimer() {
    waiting?.cancel()
    waiting = nil
    idle()
  }
  func begin() {
    guard !busy, let layer = current, canCapture() else { return }
    if kind % 3 == 1 && selectedWindowID == nil {
      NSSound.beep()
      updateHover()
      return
    }
    let screen = layer.screen
    let rect = layer.view.backingAlignedRect(layer.view.selection, options: .alignAllEdgesNearest)
    if kind % 3 == 2 && (rect.width < 8 || rect.height < 8) {
      NSSound.beep()
      return
    }
    startCapture(
      screen: screen, region: kind % 3 == 2 ? rect : nil,
      windowID: kind % 3 == 1 ? selectedWindowID : nil, shortcut: selectionShortcut)
  }

  private func startCapture(
    screen: NSScreen, region: CGRect?, windowID: CGWindowID?, shortcut: Shortcut?
  ) {
    let video = (shortcut?.mode ?? kind) >= 3
    let flags = shortcut == nil ? NSEvent.modifierFlags : []
    let copy = shortcut?.copy
      ?? (flags.contains(.control) || prefs.string(forKey: "imageAction") == "copy")
    let shadow = prefs.bool(forKey: "shadow") != flags.contains(.option)
    let delay = shortcut == nil ? prefs.integer(forKey: "delay") : 0
    let options = StillCapture.Options(hdr: hdr, pointer: prefs.bool(forKey: "pointer"), shadow: shadow)
    let format = self.format
    let hadSelection = !surfaces.isEmpty
    if hadSelection { hide(afterExposure: !video && delay == 0) }
    waiting = Task { [self] in
      if delay > 0 {
        showStatus(countdown: true)
        for n in (1...delay).reversed() {
          status?.button?.title = " \(n)s"
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
      }
      guard !Task.isCancelled else { return }
      waiting = nil
      busy = true
      idle()
      defer { busy = false }
      do {
        let mic = video ? prefs.string(forKey: "mic") : nil
        if mic != nil && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
          guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw Problem(
              "Allow microphone access in Privacy & Security or select None under Microphone.")
          }
        }
        if video {
          if hadSelection { try await Task.sleep(for: .milliseconds(110)) }
          let recording = try RecordingSession(destination: destination(ext: "mp4"))
          guard
            try await recording.start(
              screen: screen, region: region, windowID: windowID,
              hdr: hdr, audio: prefs.bool(forKey: "system"), mic: mic,
              clicks: prefs.bool(forKey: "clicks")
            )
          else { return }
          recorder = recording
          hotkeys.bind(2, kVK_Escape, controlKey | cmdKey)
          showStatus(countdown: false)
        } else {
          let source: StillCapture.Exposure
          do {
            defer { pointerTap.finishCapture() }
            let capture = try await StillCapture.available()
            if let windowID {
              source = try await capture.expose(windowID: windowID, options: options)
            } else {
              source = try await capture.expose(displayID: screen.displayID, options: options)
            }
          }
          let image = try StillCapture.crop(
            source.image(hdr: options.hdr), region: region, displaySize: screen.frame.size)
          let base = options.hdr && source.extended != nil
            ? try StillCapture.crop(source.standard, region: region, displaySize: screen.frame.size)
            : nil
          if copy {
            let payloads = await Task.detached(priority: .userInitiated) {
              StillFormat.pasteboardPayloads(image: image, hdr: options.hdr, sdrBase: base)
            }.value
            screenshotPasteboard.clearContents()
            let wrote: Bool
            if let payloads {
              let item = StillFormat.pasteboardItem(
                heic: payloads.heic, png: payloads.png, fallback: base ?? image)
              wrote = screenshotPasteboard.writeObjects([item])
            } else {
              wrote = screenshotPasteboard.writeObjects([NSImage(cgImage: image, size: .zero)])
            }
            guard wrote else {
              throw Problem("Could not copy the screenshot to the clipboard.")
            }
          } else {
            let url = destination(ext: format.ext)
            try await Task.detached(priority: .userInitiated) {
              try format.encode(image, hdr: options.hdr, sdrBase: base)
                .write(to: url, options: .withoutOverwriting)
            }.value
            await deliver(url, screen)
          }
        }
      } catch { alert(error) }
    }
  }
  func destination(ext: String) -> URL {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss.SSS"
    let name = (ext == "mp4" ? "Screen Recording " : "Screenshot ") + formatter.string(from: Date())
    return folder.appendingPathComponent(name).appendingPathExtension(ext)
  }
  func stop() {
    guard !stopping, let r = recorder else { return }
    stopping = true
    busy = true
    idle()
    hotkeys.release(2)
    Task {
      do {
        if let result = try await r.stop() {
          await deliver(r.destination, result.screen, preview: result.preview)
        }
      } catch { alert(error) }
      recorder = nil
      stopping = false
      busy = false
      idle()
    }
  }
  func deliver(_ url: URL, _ screen: NSScreen, preview: NSImage? = nil) async {
    let actionKey = url.pathExtension == "mp4" ? "movieAction" : "imageAction"
    if prefs.string(forKey: actionKey) == "open" {
      NSWorkspace.shared.open(url)
    } else if prefs.bool(forKey: "thumbnail") {
      await thumbnail.show(url, on: screen, preview: preview)
    }
  }
}
