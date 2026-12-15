import AppKit

// Local menu-bar presentation for macOS, where ActivityConfiguration isn't public.
@MainActor final class RecordingPill {
  private(set) var panel: FloatingPanel?
  private var timer: Timer?
  private var outside: Any?
  private var local: Any?
  private var start = ProcessInfo.processInfo.systemUptime
  private var button: NSStatusBarButton?
  private var action: (() -> Void)?
  private let duration = NSTextField(labelWithString: "00:00")
  private let red = NSColor(srgbRed: 1, green: 0.235, blue: 0.235, alpha: 1)

  func configure(_ button: NSStatusBarButton, stop: @escaping () -> Void) {
    self.button = button
    action = stop
    start = ProcessInfo.processInfo.systemUptime
    let image = NSImage(size: NSSize(width: 48, height: 22), flipped: false) { [red] bounds in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
      Self.drawStop(center: NSPoint(x: bounds.midX, y: bounds.midY), radius: 7, color: red)
      return true
    }
    image.isTemplate = false
    button.image = image
    button.imageScaling = .scaleNone
    button.imagePosition = .imageOnly
    button.title = ""
    button.toolTip = "Screen Recording"
    button.setAccessibilityLabel("Screen Recording")
  }

  private static func drawStop(center: NSPoint, radius: CGFloat, color: NSColor) {
    let r = NSRect(
      x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
    color.set()
    let ring = NSBezierPath(ovalIn: r.insetBy(dx: radius * 0.095, dy: radius * 0.095))
    ring.lineWidth = radius * 0.19
    ring.stroke()
    NSBezierPath(
      roundedRect: r.insetBy(dx: radius * 0.52, dy: radius * 0.52),
      xRadius: radius * 0.14, yRadius: radius * 0.14
    ).fill()
  }

  func toggle() {
    if panel != nil {
      collapse()
      return
    }
    guard let button, let anchor = button.window, let screen = anchor.screen ?? NSScreen.main else {
      return
    }
    let mid = anchor.convertToScreen(button.convert(button.bounds, to: nil)).midX
    let frame = screen.frame
    let width: CGFloat = 312
    let height: CGFloat = 82
    let target = NSRect(
      x: max(frame.minX + 10, min(mid - width / 2, frame.maxX - width - 10)),
      y: min(anchor.frame.minY, frame.maxY - 24) - height - 6, width: width, height: height)
    let window = FloatingPanel(target, shadow: true)
    window.level = .popUpMenu
    let content = NSView(frame: .init(origin: .zero, size: target.size))
    content.wantsLayer = true
    content.layer?.backgroundColor = NSColor.black.cgColor
    content.layer?.cornerRadius = 26
    content.layer?.cornerCurve = .continuous
    content.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
    content.layer?.borderWidth = 0.5
    let title = NSTextField(labelWithString: "Screen Recording")
    title.font = .systemFont(ofSize: 15, weight: .semibold)
    title.textColor = .white
    title.frame = NSRect(x: 20, y: 42, width: 222, height: 21)
    duration.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
    duration.textColor = red
    duration.frame = NSRect(x: 20, y: 19, width: 210, height: 20)
    update()
    content.addSubview(title)
    content.addSubview(duration)
    let icon = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { [red] _ in
      Self.drawStop(center: .init(x: 24, y: 24), radius: 21, color: red)
      return true
    }
    let stop = NSButton(image: icon, target: self, action: #selector(stopNow))
    stop.frame = NSRect(x: width - 67, y: 17, width: 48, height: 48)
    stop.isBordered = false
    stop.setAccessibilityLabel("Stop Recording")
    stop.toolTip = "Click to stop screen recording"
    content.addSubview(stop)
    window.contentView = content
    panel = window
    window.orderFrontRegardless()
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      window.alphaValue = 0
      window.setFrameOrigin(NSPoint(x: target.minX, y: target.minY + 9))
      NSAnimationContext.runAnimationGroup { c in
        c.duration = 0.17
        window.animator().setFrame(target, display: true)
        window.animator().alphaValue = 1
      }
    }
    timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.update() }
    }
    outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
      [weak self] _ in
      self?.collapse()
    }
    local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown])
    { [weak self, weak window, weak anchor] event in
      if event.type == .keyDown && event.keyCode == 53 {
        self?.collapse()
        return nil
      }
      if event.window !== window && event.window !== anchor { self?.collapse() }
      return event
    }
  }
  private func update() {
    let s = Int(ProcessInfo.processInfo.systemUptime - start)
    duration.stringValue =
      s >= 3600
      ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
      : String(format: "%02d:%02d", s / 60, s % 60)
  }
  @objc func stopNow() { action?() }
  func collapse() {
    timer?.invalidate()
    timer = nil
    if let outside { NSEvent.removeMonitor(outside) }
    if let local { NSEvent.removeMonitor(local) }
    outside = nil
    local = nil
    panel?.orderOut(nil)
    panel = nil
  }
  func reset() {
    collapse()
    button = nil
    action = nil
  }
}
