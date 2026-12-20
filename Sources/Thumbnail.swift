import AVFoundation
import AppKit

@MainActor
final class PreviewCard: NSView, NSDraggingSource {
  let url: URL
  let image: NSImage
  private let hdrImage: CGImage?
  private let previewLayer = CALayer()
  var edit: () -> Void = {}
  var dismiss: () -> Void = {}
  var pause: (Bool) -> Void = { _ in }
  private var start: NSPoint?
  var restingX: CGFloat = 0
  var slideOut: CGFloat = 0
  private var swiping = false
  private var distance: CGFloat = 0
  private var settle: Task<Void, Never>?
  private var lastMove: TimeInterval = 0
  private var speed: CGFloat = 0
  func moveSlide(_ proposed: CGFloat, at time: TimeInterval) {
    guard let window else { return }
    if !swiping {
      swiping = true
      lastMove = time
      speed = 0
      pause(true)
    }
    let delta = time - lastMove
    if delta > 0 { speed = (proposed - distance) / delta }
    distance = min(slideOut, max(0, proposed))
    lastMove = time
    window.setFrameOrigin(NSPoint(x: restingX + distance, y: window.frame.minY))
  }
  func finishSlide() {
    guard swiping, let window else { return }
    settle?.cancel()
    swiping = false
    start = nil
    if distance > bounds.width * 0.29 || (speed > 430 && distance > 6) {
      dismiss()
    } else {
      let target = NSRect(
        x: restingX, y: window.frame.minY, width: bounds.width, height: bounds.height)
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.16
        window.animator().setFrame(target, display: true)
      }
      pause(target.contains(NSEvent.mouseLocation))
    }
    distance = 0
  }
  private var dragging = false
  private var trackingMenu = false
  private var movie: Bool { url.pathExtension == "mp4" }
  init(size: CGSize, url: URL, image: NSImage, hdrImage: CGImage? = nil) {
    self.url = url
    self.image = image
    self.hdrImage = hdrImage
    super.init(frame: NSRect(origin: .zero, size: size))
    if let hdrImage, hdrImage.contentHeadroom > 1 {
      wantsLayer = true
      layer?.preferredDynamicRange = .high
      previewLayer.frame = bounds.insetBy(dx: 4, dy: 4)
      previewLayer.contentsGravity = .resize
      previewLayer.preferredDynamicRange = .high
      previewLayer.contentsHeadroom = CGFloat(hdrImage.contentHeadroom)
      previewLayer.contents = hdrImage
      previewLayer.borderWidth = 0.5
      previewLayer.borderColor = NSColor.white.withAlphaComponent(0.65).cgColor
      layer?.addSublayer(previewLayer)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("Markup")
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
  }
  required init?(coder: NSCoder) { fatalError() }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func accessibilityPerformPress() -> Bool {
    edit()
    return true
  }
  override func mouseEntered(with event: NSEvent) { pause(true) }
  override func mouseExited(with event: NSEvent) {
    if !trackingMenu && !dragging && !swiping && start == nil { pause(false) }
  }
  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) {
      rightMouseDown(with: event)
      return
    }
    pause(true)
    start = NSEvent.mouseLocation
  }
  override func mouseUp(with event: NSEvent) {
    if swiping {
      finishSlide()
      return
    }
    guard start != nil, !dragging else { return }
    start = nil
    if bounds.contains(convert(event.locationInWindow, from: nil)) { edit() } else { pause(false) }
  }
  override func mouseDragged(with event: NSEvent) {
    guard let start, !dragging else { return }
    let p = NSEvent.mouseLocation
    let dx = p.x - start.x
    let dy = p.y - start.y
    if swiping || dx > max(3, abs(dy)) {
      moveSlide(dx, at: event.timestamp)
      return
    }
    guard hypot(dx, dy) > 4 else { return }
    dragging = true
    self.start = nil
    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
    item.setDraggingFrame(bounds.insetBy(dx: 4, dy: 4), contents: image)
    beginDraggingSession(with: [item], event: event, source: self)
  }
  func draggingSession(
    _ session: NSDraggingSession,
    sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation { .copy }
  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint,
    operation: NSDragOperation
  ) {
    dragging = false
    if operation.isEmpty { pause(false) } else { dismiss() }
  }
  override func scrollWheel(with event: NSEvent) {
    guard event.momentumPhase.isEmpty else { return }
    if event.phase == .ended || event.phase == .cancelled {
      finishSlide()
      return
    }
    let dx = event.scrollingDeltaX * (event.isDirectionInvertedFromDevice ? 1 : -1)
    guard swiping || abs(dx) > abs(event.scrollingDeltaY) else { return }
    guard swiping || dx > 0 else { return }
    moveSlide(distance + dx * (event.hasPreciseScrollingDeltas ? 1 : 8), at: event.timestamp)
    settle?.cancel()
    settle = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
      self?.finishSlide()
    }
  }
  override func swipe(with event: NSEvent) { if event.deltaX != 0 { dismiss() } }
  private func save(to location: FileManager.SearchPathDirectory) {
    do {
      let folder = try FileManager.default.url(
        for: location, in: .userDomainMask,
        appropriateFor: nil, create: true)
      let dest = folder.appendingPathComponent(url.lastPathComponent)
      if dest.standardizedFileURL != url.standardizedFileURL {
        try FileManager.default.moveItem(at: url, to: dest)
      }
      dismiss()
    } catch { NSApp.presentError(error) }
  }
  private func open(in bundleID: String) {
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
      NSSound.beep()
      return
    }
    NSWorkspace.shared.open(
      [url], withApplicationAt: app,
      configuration: NSWorkspace.OpenConfiguration())
    dismiss()
  }
  func contextMenu() -> NSMenu {
    let menu = NSMenu()
    menu.add("Save to Desktop") { self.save(to: .desktopDirectory) }
    menu.add("Save to Documents") { self.save(to: .documentDirectory) }
    if !movie {
      menu.add("Save to Clipboard") {
        let board = NSPasteboard.general
        board.clearContents()
        if let item = StillFormat.pasteboardItem(url: self.url, fallback: self.image) {
          board.writeObjects([item])
        } else {
          board.writeObjects([self.image])
        }
        self.dismiss()
      }
    }
    menu.addItem(.separator())
    menu.add("Open in Mail") {
      guard let mail = NSSharingService(named: .composeEmail) else { return }
      mail.perform(withItems: [self.url])
      self.dismiss()
    }
    if movie {
      menu.add("Open in QuickTime Player") { self.open(in: "com.apple.QuickTimePlayerX") }
    } else {
      menu.add("Open in Messages") {
        NSSharingService(named: .composeMessage)?.perform(withItems: [self.url])
        self.dismiss()
      }
      menu.add("Open in Preview") { self.open(in: "com.apple.Preview") }
    }
    menu.add("Open in Photos") { self.open(in: "com.apple.Photos") }
    menu.addItem(.separator())
    menu.add("Show in Finder") {
      NSWorkspace.shared.activateFileViewerSelecting([self.url])
      self.dismiss()
    }
    menu.add("Delete") {
      do {
        try FileManager.default.trashItem(at: self.url, resultingItemURL: nil)
        self.dismiss()
      } catch { NSApp.presentError(error) }
    }
    menu.addItem(.separator())
    menu.add("Markup") { self.edit() }
    menu.add("Close") { self.dismiss() }
    return menu
  }
  override func rightMouseDown(with event: NSEvent) {
    trackingMenu = true
    pause(true)
    NSMenu.popUpContextMenu(contextMenu(), with: event, for: self)
    trackingMenu = false
    if let window { pause(window.frame.contains(NSEvent.mouseLocation)) }
  }
  override func draw(_ dirtyRect: NSRect) {
    (movie ? NSColor.black : NSColor.white).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
    if hdrImage != nil, (hdrImage?.contentHeadroom ?? 1) > 1 { return }
    let inner = bounds.insetBy(dx: 4, dy: 4)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: inner)
    NSColor.white.withAlphaComponent(0.65).setStroke()
    let edge = NSBezierPath(rect: inner.insetBy(dx: 0.25, dy: 0.25))
    edge.lineWidth = 0.5
    edge.stroke()
  }
}

@MainActor final class Thumbnail {
  private(set) var panel: FloatingPanel?
  private var timer: Timer?
  private var generation = 0
  func close(animated: Bool = false) {
    generation += 1
    timer?.invalidate()
    timer = nil
    guard let current = panel else { return }
    panel = nil
    if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      let card = current.contentView as? PreviewCard
    {
      let dest = card.restingX + card.slideOut
      Task { @MainActor in
        await Self.slide(current, to: dest, entering: false)
        current.orderOut(nil)
      }
    } else {
      current.orderOut(nil)
    }
  }
  // Drive position directly. Window origin changes through animator() can jump on macOS.
  private static func slide(_ window: NSWindow, to x: CGFloat, entering: Bool) async {
    let initial = window.frame.origin
    let start = ProcessInfo.processInfo.systemUptime
    let duration =
      entering ? 0.34 : max(0.075, 0.225 * abs(x - initial.x) / (window.frame.width + 25))
    while window.isVisible {
      let t = min(1, (ProcessInfo.processInfo.systemUptime - start) / duration)
      let f = entering ? 1 - pow(1 - t, 4) : t * (0.42 + 0.58 * t)
      window.setFrameOrigin(.init(x: initial.x + (x - initial.x) * f, y: initial.y))
      if t >= 1 { return }
      do { try await Task.sleep(for: .milliseconds(8)) } catch { break }
    }
  }
  private func pause(_ paused: Bool) {
    timer?.invalidate()
    guard !paused, let panel else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self, weak panel] _ in
      Task { @MainActor in
        guard let self, let panel, self.panel === panel else { return }
        self.close(animated: true)
      }
    }
  }
  func show(_ url: URL, on screen: NSScreen, preview: NSImage? = nil) async {
    close()
    let token = generation
    let movie = url.pathExtension == "mp4"
    var image = preview
    var hdrImage: CGImage?
    if image == nil && movie {
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
      generator.maximumSize = CGSize(width: 640, height: 640)
      if let frame = try? await generator.image(at: .zero) {
        image = NSImage(cgImage: frame.image, size: .zero)
      }
    } else if image == nil {
      image = NSImage(contentsOf: url)
      if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
        hdrImage = CGImageSourceCreateImageAtIndex(
          source, 0, [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary)
      }
    }
    guard let image, generation == token, image.size.width > 0, image.size.height > 0 else {
      return
    }
    let frame = screen.frame
    let scale = min(
      (frame.width * 0.1).rounded(.down) / image.size.width,
      (frame.height * 0.1).rounded(.down) / image.size.height)
    let size = CGSize(
      width: (image.size.width * scale).rounded() + 8,
      height: (image.size.height * scale).rounded() + 8)
    let rect = CGRect(
      x: frame.maxX - size.width - 25, y: frame.minY + 25,
      width: size.width, height: size.height)
    let current = FloatingPanel(rect, shadow: true)
    let view = PreviewCard(size: size, url: url, image: image, hdrImage: hdrImage)
    view.pause = { [weak self, weak current] flag in
      if self?.panel === current { self?.pause(flag) }
    }
    view.dismiss = { [weak self, weak current] in
      if self?.panel === current { self?.close(animated: true) }
    }
    view.edit = { [weak self, weak current] in
      guard let self, self.panel === current else { return }
      self.close()
      if movie {
        MovieEditor.present(url, on: screen, size: image.size)
      } else {
        NSWorkspace.shared.open(url)
      }
    }
    view.restingX = rect.minX
    view.slideOut = frame.maxX - rect.minX + 16
    current.contentView = view
    panel = current
    let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if animate {
      current.ignoresMouseEvents = true
      current.setFrameOrigin(NSPoint(x: frame.maxX - 1, y: rect.minY))
    }
    current.orderFrontRegardless()
    if animate { await Self.slide(current, to: rect.minX, entering: true) }
    if panel === current {
      current.setFrame(rect, display: true)
      current.ignoresMouseEvents = false
      pause(rect.contains(NSEvent.mouseLocation))
    }
  }
}
