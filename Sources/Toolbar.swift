import AppKit

class FloatingPanel: NSPanel {
  override var canBecomeKey: Bool { !styleMask.contains(.nonactivatingPanel) }
  override var canBecomeMain: Bool { false }
  init(_ frame: CGRect, shadow: Bool = false, activates: Bool = false) {
    super.init(
      contentRect: frame,
      styleMask: activates ? [.borderless] : [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = shadow
    hidesOnDeactivate = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    acceptsMouseMovedEvents = true
    isReleasedWhenClosed = false
    isFloatingPanel = true
    // isFloatingPanel resets the level. Set it last so both panels clear the Dock.
    level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + (shadow ? 3 : 1))
    animationBehavior = .none
  }
}

final class ToolButton: NSButton {
  var perform: (() -> Void)?
  var selected = false { didSet { needsDisplay = true } }
  var hdr = false { didSet { needsDisplay = true } }
  var hovering = false { didSet { needsDisplay = true } }
  var role = 0
  var text = "" { didSet { needsDisplay = true } }

  init(_ frame: CGRect, role: Int, label: String, action: @escaping () -> Void) {
    super.init(frame: frame)
    isBordered = false
    title = ""
    focusRingType = .none
    self.role = role
    text = label
    setAccessibilityLabel(label)
    target = self
    self.action = #selector(tap)
    perform = action
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self))
    if role < 6 { toolTip = label }
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc private func tap() { perform?() }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
  override func draw(_ dirtyRect: NSRect) {
    let ink = NSColor.labelColor.withAlphaComponent(0.76)
    let x = bounds.midX
    let y = bounds.midY
    let bg = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
    if role == 7 {
      (isHighlighted
        ? NSColor.systemBlue.blended(withFraction: 0.15, of: .black)! : NSColor.systemBlue)
        .setFill()
      bg.fill()
    } else if role >= 0 && (selected || hovering || isHighlighted) {
      NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.19 : selected ? 0.13 : 0.07).setFill()
      bg.fill()
    }
    ink.set()
    if role == -1 {
      NSColor.labelColor.withAlphaComponent(hovering ? 0.72 : 0.54).setFill()
      NSBezierPath(ovalIn: CGRect(x: x - 8, y: y - 8, width: 16, height: 16)).fill()
      NSColor.windowBackgroundColor.setStroke()
      let cross = NSBezierPath()
      for s: CGFloat in [-1, 1] {
        cross.move(to: CGPoint(x: x - 2.7, y: y - 2.7 * s))
        cross.line(to: CGPoint(x: x + 2.7, y: y + 2.7 * s))
      }
      cross.lineWidth = 1.2
      cross.lineCapStyle = .round
      cross.stroke()
    } else if role < 6 {
      let recording = role >= 3
      let shape = role % 3
      let rect = CGRect(x: x - 12.8 - (recording ? 2.5 : 0), y: y - 9.8, width: 25.6, height: 19.6)
      let path = NSBezierPath(
        roundedRect: rect, xRadius: shape == 2 ? 3 : 3.4, yRadius: shape == 2 ? 3 : 3.4)
      path.lineWidth = 1.85
      if shape == 2 { path.setLineDash([5, 1.65], count: 2, phase: 1.5) }
      path.stroke()
      if shape == 0 {
        NSBezierPath(rect: CGRect(x: rect.minX, y: rect.minY + 2.8, width: rect.width, height: 1.7))
          .fill()
        NSBezierPath(
          roundedRect: CGRect(
            x: rect.minX + 4, y: rect.maxY - 6.6, width: rect.width - 8, height: 3.9), xRadius: 1,
          yRadius: 1
        ).fill()
      } else if shape == 1 {
        for i in 0..<3 {
          NSBezierPath(
            ovalIn: CGRect(
              x: rect.minX + 3 + CGFloat(i) * 3.25, y: rect.minY + 3, width: 1.95, height: 1.95)
          ).fill()
        }
      }
      if recording {
        let ring = CGRect(x: rect.maxX - 5.2, y: rect.maxY - 7.6, width: 10.1, height: 10.1)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: ring.insetBy(dx: -1.7, dy: -1.7))
        ctx.restoreGState()
        let outer = NSBezierPath(ovalIn: ring)
        outer.lineWidth = 1.6
        outer.stroke()
        NSBezierPath(ovalIn: ring.insetBy(dx: 1.55, dy: 1.55)).fill()
      }
    } else {
      let label = NSMutableAttributedString(
        string: text,
        attributes: [
          .font: NSFont.systemFont(ofSize: 13, weight: role == 7 ? .medium : .regular),
          .foregroundColor: role == 7 ? NSColor.white : ink,
        ])
      if hdr {
        label.append(
          NSAttributedString(
            string: " in HDR",
            attributes: [
              .font: NSFont.systemFont(ofSize: 13, weight: .medium),
              .foregroundColor: NSColor.white.withAlphaComponent(0.66),
            ]))
      }
      let size = label.size()
      label.draw(at: CGPoint(x: x - size.width / 2 - (role == 6 ? 5 : 0), y: y - size.height / 2))
      if role == 6 {
        let arrow = NSBezierPath()
        arrow.move(to: CGPoint(x: bounds.maxX - 13, y: y - 1.5))
        arrow.relativeLine(to: CGPoint(x: 2.9, y: 3))
        arrow.relativeLine(to: CGPoint(x: 2.9, y: -3))
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 1.3
        arrow.stroke()
      }
    }
  }
}

final class Toolbar: NSVisualEffectView {
  static let labels = [
    "Capture Entire Screen", "Capture Selected Window", "Capture Selected Portion",
    "Record Entire Screen", "Record Selected Window", "Record Selected Portion",
  ]
  private var buttons = [ToolButton]()
  private var primary: ToolButton!
  private var options: ToolButton!
  private var virtualHovered: ToolButton?
  private var virtualPressed: ToolButton?
  private var virtualDragOffset: CGPoint?
  var choose: ((Int) -> Void)?
  var run: (() -> Void)?
  var dismiss: (() -> Void)?
  var menuProvider: (() -> NSMenu)?
  var onMenuOpen: ((Bool) -> Void)?
  override var mouseDownCanMoveWindow: Bool { true }
  override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }

  private func button(at screenPoint: CGPoint) -> ToolButton? {
    guard let window else { return nil }
    let local = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
    return subviews.compactMap { $0 as? ToolButton }.first { $0.frame.contains(local) }
  }

  func updateVirtualHover(at screenPoint: CGPoint) {
    let target = button(at: screenPoint)
    guard target !== virtualHovered else { return }
    virtualHovered?.hovering = false
    target?.hovering = true
    virtualHovered = target
  }

  func clearVirtualHover() {
    guard let prev = virtualHovered else { return }
    prev.hovering = false
    virtualHovered = nil
  }

  func handleVirtualMouseDown(at screenPoint: CGPoint) {
    updateVirtualHover(at: screenPoint)
    if let target = button(at: screenPoint) {
      virtualPressed = target
      virtualDragOffset = nil
      target.isHighlighted = true
      target.needsDisplay = true
    } else if let window, window.frame.contains(screenPoint) {
      virtualPressed = nil
      virtualDragOffset = CGPoint(
        x: screenPoint.x - window.frame.origin.x,
        y: screenPoint.y - window.frame.origin.y)
    }
  }

  func handleVirtualMouseDragged(at screenPoint: CGPoint) {
    if let pressed = virtualPressed {
      let inside = button(at: screenPoint) === pressed
      if pressed.isHighlighted != inside {
        pressed.isHighlighted = inside
        pressed.needsDisplay = true
      }
    } else if let offset = virtualDragOffset, let window {
      window.setFrameOrigin(CGPoint(x: screenPoint.x - offset.x, y: screenPoint.y - offset.y))
    }
  }

  func handleVirtualMouseUp(at screenPoint: CGPoint) {
    if let pressed = virtualPressed {
      let inside = button(at: screenPoint) === pressed
      pressed.isHighlighted = false
      pressed.needsDisplay = true
      virtualPressed = nil
      updateVirtualHover(at: screenPoint)
      if inside { pressed.perform?() }
    }
    virtualDragOffset = nil
  }
  init(kind: Int, hdr: Bool) {
    super.init(frame: CGRect(x: 0, y: 0, width: 590, height: 50))
    blendingMode = .behindWindow
    material = .popover
    state = .active
    wantsLayer = true
    layer?.cornerRadius = 16
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    layer?.borderWidth = 0.5
    layer?.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
    addSubview(
      ToolButton(CGRect(x: 7, y: 7, width: 30, height: 36), role: -1, label: "Cancel") {
        [weak self] in self?.dismiss?()
      })
    for (i, center) in [63, 111, 159.0, 227, 284, 341].enumerated() {
      let b = ToolButton(
        CGRect(x: center - 22, y: 7, width: 44, height: 36), role: i, label: Self.labels[i]
      ) { [weak self] in self?.choose?(i) }
      buttons.append(b)
      addSubview(b)
    }
    for x in [189, 376] {
      let line = NSBox(frame: CGRect(x: x, y: 13, width: 1, height: 24))
      line.boxType = .separator
      addSubview(line)
    }
    options = ToolButton(CGRect(x: 382, y: 7, width: 78, height: 36), role: 6, label: "Options") {
      [weak self] in
      guard let self, let menu = self.menuProvider?() else { return }
      self.onMenuOpen?(true)
      defer { self.onMenuOpen?(false) }
      menu.popUp(positioning: nil, at: CGPoint(x: 0, y: -5), in: self.options)
    }
    addSubview(options)
    primary = ToolButton(CGRect(x: 464, y: 7, width: 119, height: 36), role: 7, label: "Record") {
      [weak self] in self?.run?()
    }
    addSubview(primary)
    update(kind, hdr)
  }
  required init?(coder: NSCoder) { fatalError() }
  func update(_ kind: Int, _ hdr: Bool) {
    for (i, b) in buttons.enumerated() {
      b.selected = i == kind
      b.setAccessibilityValue(i == kind ? "Selected" : "")
    }
    primary.text = kind >= 3 ? "Record" : "Capture"
    primary.hdr = hdr
    primary.setAccessibilityLabel(primary.text + (hdr ? " in HDR" : ""))
    let width: CGFloat = (hdr ? 119 : 77) + (kind < 3 ? 6 : 0)
    primary.setFrameSize(CGSize(width: width, height: 36))
    let total = width + 471
    if let window {
      var rect = window.frame
      rect.origin.x += (rect.width - total) / 2
      rect.size.width = total
      window.setFrame(rect, display: true)
    } else {
      setFrameSize(CGSize(width: total, height: 50))
    }
  }
}
