import AppKit

// Lightweight SDR window dedicated exclusively to the virtual cursor so cursor
// motion never triggers or waits on full-screen HDR selection compositing.
final class CursorPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  private let cursorLayer = CALayer()
  private weak var renderedCursor: NSCursor?
  private var renderedCursorScale: CGFloat = 0
  private var renderedCursorHotSpot: CGPoint = .zero
  private var renderedCursorSize: CGSize = .zero
  private(set) var currentPoint: CGPoint?
  var isCursorVisible: Bool { !cursorLayer.isHidden }

  init(frame: CGRect) {
    super.init(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    ignoresMouseEvents = true
    isMovable = false
    isMovableByWindowBackground = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    isReleasedWhenClosed = false
    isFloatingPanel = true
    level = .init(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    animationBehavior = .none
    let host = NSView(frame: CGRect(origin: .zero, size: frame.size))
    host.wantsLayer = true
    cursorLayer.isHidden = true
    cursorLayer.zPosition = 1000
    host.layer?.addSublayer(cursorLayer)
    contentView = host
  }

  func hide() {
    currentPoint = nil
    guard !cursorLayer.isHidden else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    cursorLayer.isHidden = true
    CATransaction.commit()
  }

  func show(_ cursor: NSCursor, at point: CGPoint) {
    let scale = backingScaleFactor
    if !cursorLayer.isHidden && cursorLayer.position == point
      && renderedCursor === cursor && renderedCursorScale == scale
    {
      return
    }
    currentPoint = point
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if renderedCursor !== cursor || renderedCursorScale != scale {
      let image = cursor.image
      var rect = CGRect(origin: .zero, size: image.size)
      if let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
        cursorLayer.contents = cg
        cursorLayer.contentsScale = scale
        cursorLayer.bounds = CGRect(origin: .zero, size: image.size)
        renderedCursor = cursor
        renderedCursorScale = scale
        renderedCursorHotSpot = cursor.hotSpot
        renderedCursorSize = image.size
        cursorLayer.anchorPoint = CGPoint(
          x: renderedCursorSize.width > 0 ? renderedCursorHotSpot.x / renderedCursorSize.width : 0.5,
          y: renderedCursorSize.height > 0
            ? (renderedCursorSize.height - renderedCursorHotSpot.y) / renderedCursorSize.height : 0.5)
      }
    }
    cursorLayer.position = point
    cursorLayer.isHidden = false
    CATransaction.commit()
  }
}

final class SelectionView: NSView {
  private var outline: SelectionOutline?
  var glass: SelectionLens? { outline?.glass }
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(displayOptionsChanged),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    if let layer {
      badge.isHidden = true
      layer.addSublayer(badge)
      outline = SelectionOutline(in: layer)
      cursorLayer.isHidden = true
      cursorLayer.zPosition = 1000
      layer.addSublayer(cursorLayer)
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  var selection: CGRect = .zero {
    didSet {
      if selection != oldValue { refreshOutline(duration: isDragging ? 0 : 0.10) }
    }
  }

  var kind = 0 {
    didSet {
      guard kind != oldValue else { return }
      gesture = nil
      pendingChoice = false
      isDragging = false
      updateBadge()
      refreshOutline(duration: 0.18)
      refreshCursor()
    }
  }

  private var windowContour: WindowContour?
  private var windowRect: CGRect?
  private var pendingContour = false
  var hovered: CGRect? {
    get { windowRect }
    set { setWindow(newValue, contour: nil) }
  }

  func setWindow(_ rect: CGRect?, contour: WindowContour?, pending: Bool = false) {
    guard rect != windowRect || contour?.path !== windowContour?.path || pending != pendingContour
    else { return }
    windowRect = rect
    windowContour = contour
    pendingContour = pending
    if isWindow {
      glass?.discardPreviousWindow()
      refreshOutline()
    }
  }

  var onHover: ((CGPoint) -> Void)?
  var onDetach: (() -> Void)?
  var captureOnRelease = false
  var virtualCursor = false
  weak var cursorOverlay: CursorPanel?
  var onChoose: (() -> Void)?
  var onChange: ((CGRect) -> Void)?
  var onCommit: ((CGRect) -> Void)?

  private enum Handle {
    case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left

    var horizontal: CGFloat {
      switch self {
      case .bottomLeft, .left, .topLeft: 0
      case .bottom, .top: 0.5
      case .bottomRight, .right, .topRight: 1
      }
    }

    var vertical: CGFloat {
      switch self {
      case .bottomLeft, .bottom, .bottomRight: 0
      case .left, .right: 0.5
      case .topLeft, .top, .topRight: 1
      }
    }

    var cursor: NSCursor {
      let position: NSCursor.FrameResizePosition
      switch self {
      case .bottomLeft: position = .bottomLeft
      case .bottom: position = .bottom
      case .bottomRight: position = .bottomRight
      case .right: position = .right
      case .topRight: position = .topRight
      case .top: position = .top
      case .topLeft: position = .topLeft
      case .left: position = .left
      }
      return .frameResize(position: position, directions: .all)
    }

  }

  private enum Edit {
    case redraw
    case move
    case resize(Handle)
  }

  private struct Gesture {
    let edit: Edit
    let start: CGPoint
    let original: CGRect
  }

  private var mouseTracking: NSTrackingArea?
  private var gesture: Gesture?
  private var isDragging = false
  private var pendingChoice = false
  private var isRegion: Bool { kind == 2 || kind == 5 }
  var trackingWindowClick: Bool { isWindow && gesture != nil }
  private var isWindow: Bool { kind == 1 || kind == 4 }

  private var highlight: CGRect {
    let rect = isRegion ? selection : (isWindow ? (hovered ?? .zero).intersection(bounds) : .zero)
    guard !rect.isEmpty, window != nil else { return rect }
    return backingAlignedRect(rect, options: .alignAllEdgesNearest)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else { glass?.stop(); return }
    refreshOutline()
  }

  @objc private func displayOptionsChanged() {
    if window != nil { refreshOutline() }
  }

  private func refreshOutline(duration: CFTimeInterval = 0) {
    let rect = isWindow && pendingContour ? .zero : highlight
    let display = window?.screen ?? NSScreen.main
    let windowPath: CGPath? = isWindow && !pendingContour && !rect.isEmpty ? hovered.map {
      windowContour?.placed(in: $0) ?? CGPath(rect: $0, transform: nil)
    } : nil
    outline?.update(
      rect, in: bounds, windowPath: windowPath,
      windowShapeID: windowContour.map { ObjectIdentifier($0.path) },
      dim: isWindow || (isRegion && (!captureOnRelease || !rect.isEmpty)),
      extended: (display?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1,
      duration: duration, keepLensStream: isWindow && pendingContour)
  }

  private let badge = CALayer()
  private let cursorLayer = CALayer()
  private weak var renderedCursor: NSCursor?
  private var renderedCursorScale: CGFloat = 0
  private var renderedCursorHotSpot: CGPoint = .zero
  private var renderedCursorSize: CGSize = .zero
  private var lastCursorPoint: CGPoint?
  private var label = "" as NSString
  private let attributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
    .foregroundColor: NSColor.white,
  ]

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let mouseTracking { removeTrackingArea(mouseTracking) }
    mouseTracking = nil
    guard !virtualCursor else { return }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    mouseTracking = area
  }

  override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }
  override func scrollWheel(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
  override func magnify(with event: NSEvent) {}
  override func swipe(with event: NSEvent) {}
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  override func cursorUpdate(with event: NSEvent) {
    if !virtualCursor { updateCursor(at: localPoint(for: event)) }
  }

  override func mouseEntered(with event: NSEvent) {
    // A click-through panel receives synthetic tracking-area entries when
    // ordered. In virtual mode the event tap owns the pointer position.
    if !virtualCursor { mouseMoved(with: event) }
  }

  override func mouseExited(with event: NSEvent) {
    if gesture == nil { NSCursor.arrow.set() }
  }

  override func mouseMoved(with event: NSEvent) {
    // AppKit can echo motion at the underlying control. Only the tap knows
    // the selection cursor's location when using a virtual cursor.
    if !virtualCursor { trackMove(event) }
  }

  func trackMove(_ event: NSEvent) {
    let point = localPoint(for: event)
    updateCursor(at: point)
    onHover?(point)
  }

  override func mouseDown(with event: NSEvent) {
    let point = localPoint(for: event)
    pendingChoice = false
    isDragging = false
    gesture = nil
    guard isRegion else {
      onHover?(point)
      // Keep the highlighted target through mouse-up or a deliberate drag.
      refreshOutline()
      pendingChoice = !isWindow || !highlight.isEmpty
      if isWindow {
        let rect = highlight
        let move =
          rect.contains(point) && (rect.width < bounds.width || rect.height < bounds.height)
        gesture = Gesture(edit: move ? .move : .redraw, start: point, original: rect)
      }
      return
    }

    refreshOutline()
    let edit: Edit
    if let handle = handle(at: point) {
      edit = .resize(handle)
    } else if selection.contains(point) {
      edit = .move
      pendingChoice = event.clickCount == 2
    } else {
      edit = .redraw
    }
    gesture = Gesture(edit: edit, start: point, original: selection)
    updateCursor(at: point)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let gesture else { return }
    let point = localPoint(for: event)
    let dx = point.x - gesture.start.x
    let dy = point.y - gesture.start.y
    if isWindow {
      guard hypot(dx, dy) >= 3 else { return }
      // The mode change clears the old hover gesture. Keep its original anchor.
      onDetach?()
      guard isRegion else { return }
      self.gesture = gesture
      updateCursor(at: point)
    }
    pendingChoice = false
    isDragging = true
    if virtualCursor { updateCursor(at: point) }
    switch gesture.edit {
    case .redraw:
      let start = bounded(gesture.start)
      let end = bounded(point)
      guard abs(dx) >= 3 || abs(dy) >= 3 else { return }
      let w = max(16, abs(start.x - end.x))
      let h = max(16, abs(start.y - end.y))
      let rect = CGRect(
        x: dx < 0 ? start.x - w : start.x, y: dy < 0 ? start.y - h : start.y,
        width: w, height: h)
      setUserSelection(moved(rect, dx: 0, dy: 0))
    case .move:
      setUserSelection(moved(gesture.original, dx: dx, dy: dy))
    case .resize(let handle):
      setUserSelection(resized(gesture.original, from: handle, dx: dx, dy: dy))
    }
    updateBadge()
  }

  override func mouseUp(with event: NSEvent) {
    let point = localPoint(for: event)
    let choose = (pendingChoice && !isDragging && bounds.contains(point))
      || (captureOnRelease && isRegion && isDragging && !selection.isEmpty)
    pendingChoice = false
    gesture = nil
    if isDragging { onCommit?(selection) }
    isDragging = false
    updateBadge()
    updateCursor(at: point)
    if choose { onChoose?() }
  }

  func nudge(dx: CGFloat, dy: CGFloat) {
    guard isRegion, !selection.isEmpty else { return }
    setUserSelection(moved(selection, dx: dx, dy: dy))
    refreshCursor()
  }

  private func setUserSelection(_ rect: CGRect) {
    guard rect != selection else { return }
    selection = rect
    onChange?(rect)
    if !isDragging { onCommit?(rect) }
  }

  private func localPoint(for event: NSEvent) -> CGPoint {
    convert(event.locationInWindow, from: nil)
  }

  private func bounded(_ point: CGPoint) -> CGPoint {
    CGPoint(
      x: min(max(bounds.minX, point.x), bounds.maxX),
      y: min(max(bounds.minY, point.y), bounds.maxY)
    )
  }

  private func moved(_ rect: CGRect, dx: CGFloat, dy: CGFloat) -> CGRect {
    let width = min(rect.width, bounds.width)
    let height = min(rect.height, bounds.height)
    return CGRect(
      x: min(max(bounds.minX, rect.minX + dx), bounds.maxX - width),
      y: min(max(bounds.minY, rect.minY + dy), bounds.maxY - height),
      width: width,
      height: height
    )
  }

  private func resized(_ rect: CGRect, from handle: Handle, dx: CGFloat, dy: CGFloat) -> CGRect {
    let minX =
      handle.horizontal == 0 ? max(bounds.minX, min(rect.maxX - 16, rect.minX + dx)) : rect.minX
    let maxX =
      handle.horizontal == 1 ? min(bounds.maxX, max(rect.minX + 16, rect.maxX + dx)) : rect.maxX
    let minY =
      handle.vertical == 0 ? max(bounds.minY, min(rect.maxY - 16, rect.minY + dy)) : rect.minY
    let maxY =
      handle.vertical == 1 ? min(bounds.maxY, max(rect.minY + 16, rect.maxY + dy)) : rect.maxY
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  private func handle(at point: CGPoint) -> Handle? {
    guard !selection.isEmpty else { return nil }
    if hypot(point.x - selection.midX, point.y - selection.midY) < 4 { return nil }
    let r = selection
    guard r.insetBy(dx: -7, dy: -7).contains(point) else { return nil }
    let x = min(abs(point.x - r.minX), abs(point.x - r.maxX))
    let y = min(abs(point.y - r.minY), abs(point.y - r.maxY))
    let left = point.x < r.midX
    let bottom = point.y < r.midY
    let corner = min(15, min(r.width, r.height) / 3)
    if x <= corner, y <= corner {
      return left ? (bottom ? .bottomLeft : .topLeft) : (bottom ? .bottomRight : .topRight)
    }
    if x <= min(5, r.width / 4) { return left ? .left : .right }
    if y <= min(5, r.height / 4) { return bottom ? .bottom : .top }
    return nil
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    if isRegion { addCursorRect(bounds, cursor: .crosshair) }
  }

  func hideVirtualCursor() {
    lastCursorPoint = nil
    cursorOverlay?.hide()
    if !cursorLayer.isHidden {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      cursorLayer.isHidden = true
      CATransaction.commit()
    }
  }

  func showVirtualArrow(at screenPoint: CGPoint) {
    guard virtualCursor, let window else { return }
    let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
    guard bounds.contains(point) else {
      hideVirtualCursor()
      return
    }
    lastCursorPoint = point
    if let overlay = cursorOverlay {
      if !cursorLayer.isHidden {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.isHidden = true
        CATransaction.commit()
      }
      overlay.show(.arrow, at: point)
    } else {
      updateCursor(at: point)
    }
  }

  func refreshCursor(at screenPoint: CGPoint? = nil) {
    window?.invalidateCursorRects(for: self)
    guard let window else { return }
    if virtualCursor {
      if let screenPoint {
        updateCursor(at: convert(window.convertPoint(fromScreen: screenPoint), from: nil))
      } else if let point = cursorOverlay?.currentPoint {
        updateCursor(at: point)
      } else if !cursorLayer.isHidden {
        updateCursor(at: cursorLayer.position)
      } else {
        updateCursor(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
      }
    } else {
      updateCursor(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
  }

  private func desiredCursor(at point: CGPoint) -> NSCursor {
    guard isRegion else {
      return isWindow ? .pointingHand : .arrow
    }
    if let gesture {
      switch gesture.edit {
      case .redraw: return .crosshair
      case .move: return .closedHand
      case .resize(let handle): return handle.cursor
      }
    } else if let handle = handle(at: point) {
      return handle.cursor
    } else {
      return .crosshair
    }
  }

  private func updateCursor(at point: CGPoint) {
    guard bounds.contains(point) else {
      lastCursorPoint = nil
      if virtualCursor { hideVirtualCursor() }
      return
    }
    let cursor = desiredCursor(at: point)
    if virtualCursor {
      if let overlay = cursorOverlay {
        lastCursorPoint = point
        if !cursorLayer.isHidden {
          CATransaction.begin()
          CATransaction.setDisableActions(true)
          cursorLayer.isHidden = true
          CATransaction.commit()
        }
        overlay.show(cursor, at: point)
        return
      }
      let scale = window?.backingScaleFactor ?? 2
      if !cursorLayer.isHidden && cursorLayer.position == point
        && renderedCursor === cursor && renderedCursorScale == scale
      {
        return
      }
      lastCursorPoint = point
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      if renderedCursor !== cursor || renderedCursorScale != scale {
        let image = cursor.image
        var rect = CGRect(origin: .zero, size: image.size)
        if let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
          cursorLayer.contents = cg
          cursorLayer.contentsScale = scale
          cursorLayer.bounds = CGRect(origin: .zero, size: image.size)
          renderedCursor = cursor
          renderedCursorScale = scale
          renderedCursorHotSpot = cursor.hotSpot
          renderedCursorSize = image.size
        }
      }
      cursorLayer.anchorPoint = CGPoint(
        x: renderedCursorSize.width > 0 ? renderedCursorHotSpot.x / renderedCursorSize.width : 0.5,
        y: renderedCursorSize.height > 0
          ? (renderedCursorSize.height - renderedCursorHotSpot.y) / renderedCursorSize.height : 0.5)
      cursorLayer.position = point
      cursorLayer.isHidden = false
      CATransaction.commit()
    } else {
      cursor.set()
    }
  }

  // A move only changes a small layer's position. Rasterize the size readout
  // again when its text or backing scale changes, never the full-screen view.
  private func updateBadge() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    badge.isHidden = !isRegion || !isDragging
    guard !badge.isHidden else { return }
    let text = "\(Int(selection.width.rounded())) × \(Int(selection.height.rounded()))" as NSString
    let scale = window?.backingScaleFactor ?? 2
    if text != label || badge.contentsScale != scale {
      label = text
      let size = label.size(withAttributes: attributes)
      let rect = CGRect(x: 0, y: 0, width: size.width + 14, height: size.height + 7)
      let pixels = convertToBacking(rect).integral.size
      guard
        let context = CGContext(
          data: nil, width: Int(pixels.width), height: Int(pixels.height),
          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return }
      context.scaleBy(x: scale, y: scale)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      NSColor.black.withAlphaComponent(0.76).setFill()
      NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
      label.draw(at: CGPoint(x: 7, y: 3.5), withAttributes: attributes)
      NSGraphicsContext.restoreGraphicsState()
      badge.contentsScale = scale
      badge.contents = context.makeImage()
      badge.bounds = CGRect(x: 0, y: 0, width: pixels.width / scale, height: pixels.height / scale)
    }
    let width = badge.bounds.width
    let height = badge.bounds.height
    let x = min(max(bounds.minX + 4, selection.midX - width / 2), bounds.maxX - width - 4)
    let below = selection.minY - height - 9
    let y = below >= bounds.minY + 4 ? below : min(bounds.maxY - height - 4, selection.minY + 9)
    badge.frame.origin = CGPoint(x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale)
  }
}
