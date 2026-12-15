import AVFoundation
import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

extension NSScreen {
  var displayID: CGDirectDisplayID {
    (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
  }
}

// Keep the whole drag on the selection surface even when the toolbar is key.
final class SelectionPanel: FloatingPanel {
  let selection: SelectionView
  init(frame: CGRect) {
    let bounds = CGRect(origin: .zero, size: frame.size)
    selection = SelectionView(frame: bounds)
    super.init(frame, activates: true)
    ignoresMouseEvents = false
    isMovable = false
    isMovableByWindowBackground = false
    level = .init(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
    // The clear center is visual only. Keep a continuous hit surface across the
    // display, independent of the moving mask, including when the mask is hidden.
    isOpaque = false
    backgroundColor = NSColor.black.withAlphaComponent(0.05)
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

// Mouse hit testing honors window order and click-through regions. Query the
// window below the selector so Pinch never has to hide or pass a real click.
@MainActor private struct WindowHit {
  let id: CGWindowID
  let frame: CGRect

  static func pick(at point: CGPoint, below panel: NSWindow) -> WindowHit? {
    guard let primary = NSScreen.screens.first else { return nil }
    var below = panel.windowNumber
    var visited = Set<Int>()
    while below > 0 {
      let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: below)
      guard number > 0, visited.insert(number).inserted, let id = CGWindowID(exactly: number)
      else { return nil }
      below = number
      guard
        let info =
          (CGWindowListCopyWindowInfo(
            [.optionIncludingWindow, .excludeDesktopElements], id) as? [[String: Any]])?.first,
        let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
        let level = info[kCGWindowLayer as String] as? Int,
        level >= 0, level < NSWindow.Level.mainMenu.rawValue,
        (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
        let bounds = info[kCGWindowBounds as String] as? NSDictionary,
        let box = CGRect(dictionaryRepresentation: bounds),
        box.width > 10, box.height > 10
      else { continue }
      // Quartz is top-down relative to the primary display. Keep the complete
      // window in global AppKit points until each display clips its own part.
      let frame = CGRect(
        x: box.minX, y: primary.frame.maxY - box.maxY,
        width: box.width, height: box.height)
      if frame.contains(point) { return WindowHit(id: id, frame: frame) }
    }
    return nil
  }
}

private final class Surface {
  let screen: NSScreen
  let panel: SelectionPanel
  let view: SelectionView
  @MainActor init(_ screen: NSScreen) {
    self.screen = screen
    panel = SelectionPanel(frame: screen.frame)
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
  private var previousApp: NSRunningApplication?
  private var monitor: Any?
  private(set) var selectedWindowID: CGWindowID?
  var recorder: RecordingSession?
  var waiting: Task<Void, Never>?
  var busy = false
  private var shortcutRetry: Timer?
  var bound = false
  var stopping = false
  enum ScreenshotDestination: String {
    case clipboard, disk
  }

  // A Services destination lives only for the current screenshot selection.
  var shortcutDestination: ScreenshotDestination?
  var screenshotPasteboard = NSPasteboard.general

  func shouldCopyScreenshot(control: Bool) -> Bool {
    guard !isVideo else { return false }
    if let shortcutDestination { return shortcutDestination == .clipboard }
    return control || prefs.string(forKey: "imageAction") == "copy"
  }

  var kind: Int {
    get { prefs.integer(forKey: "kind") }
    set {
      if newValue >= 3 { shortcutDestination = nil }
      prefs.set(newValue, forKey: "kind")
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

  func bindShortcut() {
    guard !bound else { return }
    bound = hotkeys.bind(1, kVK_ANSI_5, cmdKey | shiftKey)
    prefs.set(bound ? getpid() : 0, forKey: "boundPID")
    if bound {
      shortcutRetry?.invalidate()
      shortcutRetry = nil
    } else if shortcutRetry == nil {
      shortcutRetry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
        DispatchQueue.main.async { self?.bindShortcut() }
      }
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    prefs.register(defaults: [
      "hdr": true, "kind": 5, "remember": true,
      "thumbnail": true,
    ])
    hotkeys.pressed = { [weak self] id in
      guard let self else { return }
      if id == 2 { self.stop() } else { self.toggle() }
    }
    NSApp.servicesProvider = self
    bindShortcut()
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

  // No pasteboard input is required. Each Services entry opens its own mode
  // without committing a capture, stopping a recording, or skipping a timer.
  @objc(openPinchMode:userData:error:)
  func openPinchMode(
    _ pasteboard: NSPasteboard, userData: String?,
    error: AutoreleasingUnsafeMutablePointer<NSString?>?
  ) {
    guard let userData else { return }
    let fields = userData.split(separator: ":", omittingEmptySubsequences: false)
    guard let value = fields.last, let mode = Int(value), Toolbar.labels.indices.contains(mode)
    else { return }
    let destination: ScreenshotDestination?
    if fields.count == 1 {
      guard mode >= 3 else { return }
      destination = nil
    } else {
      guard fields.count == 2, mode < 3,
        let choice = ScreenshotDestination(rawValue: String(fields[0]))
      else { return }
      destination = choice
    }
    guard recorder == nil, waiting == nil, !busy, !stopping, NSApp.modalWindow == nil else {
      return
    }
    if let panel = barWindow, panel.isVisible, panel.isOnActiveSpace, !NSApp.isHidden {
      shortcutDestination = destination
      kind = mode
      NSApp.activate()
      current?.panel.makeKey()
    } else {
      prefs.set(mode, forKey: "kind")
      show(destination: destination)
    }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    guard NSApp.modalWindow == nil else { return false }
    if recorder == nil && waiting == nil && !busy && barWindow?.isVisible != true { show() }
    return true
  }
  func applicationDidChangeScreenParameters(_ notification: Notification) {
    guard bar != nil else { return }
    let frames = NSScreen.screens.map { $0.frame }
    if frames != surfaces.map({ $0.panel.frame }) {
      show(destination: shortcutDestination)
    }
  }
  @objc private func dismissSelection(_ notification: Notification) {
    if bar != nil { hide(restoreFocus: false) }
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
    } else if let panel = barWindow,
      !NSApp.isHidden && panel.isVisible && panel.isOnActiveSpace
        && panel.occlusionState.contains(.visible)
    {
      hide()
    } else if !busy {
      show()
    }
  }
  private func monitorSelectionKeys() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.barWindow?.isVisible == true, NSApp.modalWindow == nil else {
        return event
      }
      if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
        event.keyCode == kVK_ANSI_Q
      {
        self.hide()
        NSApp.terminate(nil)
        return nil
      }
      let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
      switch event.keyCode {
      case 53: self.hide()
      case 36, 76:
        self.updateHover()
        self.begin()
      case UInt16(kVK_Space):
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        else { return event }
        // Keep the capture type and any one-shot Copy or Disk destination.
        // Holding Space must not switch back to a region.
        if !event.isARepeat && self.kind % 3 != 1 { self.kind = self.isVideo ? 4 : 1 }
      case 123: self.current?.view.nudge(dx: -step, dy: 0)
      case 124: self.current?.view.nudge(dx: step, dy: 0)
      case 125: self.current?.view.nudge(dx: 0, dy: -step)
      case 126: self.current?.view.nudge(dx: 0, dy: step)
      case 48: self.kind = (self.kind + (event.modifierFlags.contains(.shift) ? 5 : 1)) % 6
      default: return event
      }
      return nil
    }
  }

  func show(destination: ScreenshotDestination? = nil) {
    if bar != nil { hide() }
    guard CGPreflightScreenCaptureAccess() else {
      permission(destination: destination)
      return
    }
    if NSApp.isHidden { NSApp.unhideWithoutActivation() }
    guard
      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
        ?? NSScreen.main
    else { return }
    shortcutDestination = destination
    thumbnail.close()
    previousApp = NSWorkspace.shared.frontmostApplication
    let toolbar = Toolbar(kind: kind, hdr: hdr)
    toolbar.run = { [weak self] in self?.begin() }
    toolbar.dismiss = { [weak self] in self?.hide() }
    toolbar.choose = { [weak self] in self?.kind = $0 }
    toolbar.menuProvider = { [weak self] in self?.options() ?? NSMenu() }
    bar = toolbar
    for s in NSScreen.screens {
      let layer = Surface(s)
      let view = layer.view
      let saved = NSRectFromString(prefs.string(forKey: "region.\(s.displayID)") ?? "")
      let bounds = view.bounds
      if prefs.bool(forKey: "remember"), saved.width >= 16, saved.height >= 16,
        bounds.contains(saved)
      {
        view.selection = saved
      } else {
        view.selection = bounds.insetBy(dx: bounds.width * 0.20, dy: bounds.height * 0.21).integral
      }
      view.onChange = { [weak self, weak layer] _ in self?.current = layer }
      view.onCommit = { [weak layer] rect in
        guard let layer else { return }
        if prefs.bool(forKey: "remember"), rect.width >= 16, rect.height >= 16 {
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
        if self.kind % 3 == 1 { self.hover(point, on: layer) }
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
    let size = toolbar.frame.size
    let y = max(screen.frame.minY + 36, screen.visibleFrame.minY + 40)
    let rect = CGRect(
      x: (screen.frame.midX - size.width / 2).rounded(), y: y, width: size.width,
      height: size.height)
    let panel = FloatingPanel(rect, shadow: true, activates: true)
    panel.level = .init(rawValue: NSWindow.Level.mainMenu.rawValue + 6)
    panel.contentView = toolbar
    panel.isMovableByWindowBackground = true
    barWindow = panel
    monitorSelectionKeys()
    panel.orderFrontRegardless()
    NSApp.activate()
    current?.panel.makeKey()
    refresh()
  }
  func refresh() {
    let title = shortcutDestination.map { $0 == .clipboard ? "Copy" : "Save" }
    bar?.update(kind, hdr, screenshotTitle: title)
    for layer in surfaces { layer.view.kind = kind }
    if kind % 3 == 1 {
      updateHover()
      // Recheck the stack under a stationary pointer if a window moves,
      // opens or closes. Mouse events and clicks still resolve immediately.
      if windowTracking == nil {
        windowTracking = Task { [weak self] in
          while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self else { return }
            self.updateHover()
          }
        }
      }
    } else {
      stopWindowTracking()
    }
  }

  private func stopWindowTracking() {
    windowTracking?.cancel()
    windowTracking = nil
    selectedWindowID = nil
    for surface in surfaces { surface.view.hovered = nil }
  }

  private func updateHover() {
    guard kind % 3 == 1, !surfaces.contains(where: { $0.view.trackingWindowClick }) else { return }
    let point = NSEvent.mouseLocation
    guard barWindow?.frame.contains(point) != true,
      let layer = surfaces.first(where: { $0.screen.frame.contains(point) })
    else { return }
    hover(layer.panel.convertPoint(fromScreen: point), on: layer)
  }

  private func hover(_ point: CGPoint, on layer: Surface) {
    guard !layer.view.trackingWindowClick else { return }
    let location = layer.panel.convertPoint(toScreen: point)
    let match = WindowHit.pick(at: location, below: layer.panel)
    current = layer
    selectedWindowID = match?.id
    for surface in surfaces {
      surface.view.hovered = match.map { surface.panel.convertFromScreen($0.frame) }
    }
  }
  func hide(restoreFocus: Bool = true) {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    shortcutDestination = nil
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
    if restoreFocus, NSApp.isActive, let previousApp, !previousApp.isTerminated,
      previousApp.processIdentifier != getpid()
    {
      NSApp.yieldActivation(to: previousApp)
      previousApp.activate()
    }
    previousApp = nil
  }
  func alert(_ error: Error) {
    NSApp.activate()
    let alert = NSAlert()
    alert.messageText = "Pinch"
    alert.informativeText = error.localizedDescription
    alert.runModal()
  }
  func permission(destination: ScreenshotDestination? = nil) {
    hide()
    if CGRequestScreenCaptureAccess() {
      if CGPreflightScreenCaptureAccess() {
        prefs.set(true, forKey: "screenAccessAtLaunch")
        show(destination: destination)
      } else {
        alert(Problem("Reopen Pinch to finish enabling screen access."))
      }
      return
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
  }
  func cancelTimer() {
    waiting?.cancel()
    waiting = nil
    idle()
  }
  func begin() {
    guard !busy, let layer = current else { return }
    guard CGPreflightScreenCaptureAccess() else {
      permission(destination: shortcutDestination)
      return
    }
    if kind % 3 == 1 && selectedWindowID == nil {
      NSSound.beep()
      updateHover()
      return
    }
    let screen = layer.screen
    let rect = layer.view.selection.integral
    if kind % 3 == 2 && (rect.width < 8 || rect.height < 8) {
      NSSound.beep()
      return
    }
    let crop =
      kind % 3 == 2
      ? CGRect(
        x: rect.minX, y: layer.view.bounds.height - rect.maxY, width: rect.width,
        height: rect.height) : nil
    let windowID = kind % 3 == 1 ? selectedWindowID : nil
    let copy = shouldCopyScreenshot(control: NSEvent.modifierFlags.contains(.control))
    let shadow = prefs.bool(forKey: "shadow") != NSEvent.modifierFlags.contains(.option)
    hide()
    let delay = prefs.integer(forKey: "delay")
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
        let mic = isVideo ? prefs.string(forKey: "mic") : nil
        if mic != nil && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
          guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw Problem(
              "Allow microphone access in Privacy & Security or select None under Microphone.")
          }
        }
        try await Task.sleep(for: .milliseconds(110))
        if isVideo {
          let recording = try RecordingSession(destination: destination(ext: "mp4"))
          guard
            try await recording.start(
              screen: screen, region: crop == nil ? nil : rect, windowID: windowID,
              hdr: hdr, audio: prefs.bool(forKey: "system"), mic: mic,
              clicks: prefs.bool(forKey: "clicks")
            )
          else { return }
          recorder = recording
          hotkeys.bind(2, kVK_Escape, controlKey | cmdKey)
          showStatus(countdown: false)
        } else {
          let list = try await ScreenCaptureKit.SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true)
          let target: Target
          if let windowID {
            guard let window = list.windows.first(where: { $0.windowID == windowID }) else {
              throw Problem("The selected window is no longer available.")
            }
            target = Target(window: window, scale: screen.backingScaleFactor)
          } else {
            guard let display = list.displays.first(where: { $0.displayID == screen.displayID })
            else { throw Problem("The display was disconnected.") }
            target = Target(
              display: display, crop: crop, scale: screen.backingScaleFactor,
              excluding: list.applications.filter { $0.processID == getpid() })
          }
          let image = try await target.image(
            pointer: prefs.bool(forKey: "pointer"), hdr: hdr, shadow: shadow)
          if copy {
            screenshotPasteboard.clearContents()
            guard screenshotPasteboard.writeObjects([NSImage(cgImage: image, size: .zero)]) else {
              throw Problem("Could not copy the screenshot to the clipboard.")
            }
          } else {
            let format = self.format
            let hdr = self.hdr
            let url = destination(ext: format.ext)
            try await Task.detached(priority: .userInitiated) {
              try format.encode(image, hdr: hdr).write(to: url, options: .withoutOverwriting)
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
    let name = (isVideo ? "Screen Recording " : "Screenshot ") + formatter.string(from: Date())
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
    if prefs.string(forKey: command) == "open" {
      NSWorkspace.shared.open(url)
    } else if prefs.bool(forKey: "thumbnail") {
      await thumbnail.show(url, on: screen, preview: preview)
    }
  }
}
