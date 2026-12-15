import AVFoundation
import AVKit
import AppKit

// Keep the compressed tracks when trimming. Never replace the original on a failed export.
enum MovieTrim {
  static func save(_ url: URL, range: CMTimeRange) async throws {
    guard range.isValid, !range.isEmpty,
      let exporter = AVAssetExportSession(
        asset: AVURLAsset(url: url),
        presetName: AVAssetExportPresetPassthrough)
    else {
      throw Problem("This recording could not be trimmed.")
    }
    let tmp = url.deletingLastPathComponent().appendingPathComponent(".pinch-\(UUID()).mp4")
    defer { try? FileManager.default.removeItem(at: tmp) }
    exporter.timeRange = range
    try await exporter.export(to: tmp, as: .mp4)
    let result = AVURLAsset(url: tmp)
    guard try await result.load(.duration).seconds > 0,
      try await !result.loadTracks(withMediaType: .video).isEmpty
    else {
      throw Problem("The trimmed recording contains no video.")
    }
    _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
  }
}

@MainActor final class MovieEditor: NSObject, NSWindowDelegate {
  private static var editors: [URL: MovieEditor] = [:]
  static func present(_ url: URL, on screen: NSScreen, size: CGSize) {
    guard FileManager.default.fileExists(atPath: url.path) else {
      NSSound.beep()
      return
    }
    let editor = editors[url] ?? MovieEditor(url, on: screen, size: size)
    editors[url] = editor
    NSApp.activate()
    editor.window.makeKeyAndOrderFront(nil)
    editor.window.makeFirstResponder(editor.player)
  }
  private let url: URL
  let window: NSPanel
  let player = AVPlayerView()
  private let controls = NSStackView()
  private var picker: NSSharingServicePicker?
  private var working = false
  private var edited: CMTimeRange?
  private var observing: NSKeyValueObservation?
  private var trimButton: NSButton!
  private var doneButton: NSButton!
  private var shareButton: NSButton!

  init(_ url: URL, on screen: NSScreen, size: CGSize) {
    self.url = url
    let bounds = screen.visibleFrame.insetBy(dx: 48, dy: 40)
    let aspect = max(0.1, size.width / size.height)
    let width = min(bounds.width, max(380, min(size.width * 2, (bounds.height - 50) * aspect)))
    let height = min(bounds.height, max(260, width / aspect + 40))
    let rect = NSRect(
      x: bounds.midX - width / 2, y: bounds.midY - height / 2,
      width: width, height: height
    ).integral
    window = NSPanel(
      contentRect: rect, styleMask: [.titled, .fullSizeContentView, .resizable, .closable],
      backing: .buffered, defer: false)
    super.init()
    window.isReleasedWhenClosed = false
    window.hidesOnDeactivate = false
    window.delegate = self
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.title = "Screen Recording"
    window.isMovableByWindowBackground = true
    window.minSize = NSSize(width: 330, height: 217)
    window.standardWindowButton(.closeButton)?.isHidden = true
    window.standardWindowButton(.zoomButton)?.isHidden = true
    window.standardWindowButton(.miniaturizeButton)?.isHidden = true
    let body = window.contentView!
    let close = NSButton(
      image: NSImage(
        systemSymbolName: "xmark.circle.fill",
        accessibilityDescription: "Close")!,
      target: self, action: #selector(closeEditor))
    close.isBordered = false
    close.contentTintColor = .secondaryLabelColor
    close.setAccessibilityLabel("Close")
    close.keyEquivalent = "\u{1b}"
    controls.orientation = .horizontal
    controls.spacing = 8
    trimButton = control("Trim", "timeline.selection", 49, #selector(trim))
    doneButton = control("Done", nil, 56, #selector(done))
    _ = control("Delete", "trash", 42, #selector(trash))
    shareButton = control("Share", "square.and.arrow.up", 42, #selector(share(_:)))
    trimButton.isEnabled = false
    for view in [player, close, controls] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      body.addSubview(view)
    }
    NSLayoutConstraint.activate([
      close.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 10),
      close.centerYAnchor.constraint(equalTo: body.topAnchor, constant: 21),
      close.widthAnchor.constraint(equalToConstant: 22),
      controls.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -8),
      controls.centerYAnchor.constraint(equalTo: body.topAnchor, constant: 20),
      player.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 6),
      player.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -6),
      player.topAnchor.constraint(equalTo: body.topAnchor, constant: 40),
      player.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -6),
    ])
    player.preferredDisplayDynamicRange = .high
    player.controlsStyle = .floating
    player.showsSharingServiceButton = true
    let item = AVPlayerItem(url: url)
    player.player = AVPlayer(playerItem: item)
    observing = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
      Task { @MainActor in
        self?.trimButton.isEnabled = item.status == .readyToPlay
      }
    }
  }
  private func control(_ title: String, _ symbol: String?, _ width: CGFloat, _ action: Selector)
    -> NSButton
  {
    let button = NSButton(title: title, target: self, action: action)
    button.bezelStyle = .accessoryBarAction
    if let symbol, let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
      button.image = icon
      button.imagePosition = .imageOnly
    }
    button.toolTip = title
    button.setAccessibilityLabel(title)
    button.widthAnchor.constraint(equalToConstant: width).isActive = true
    button.heightAnchor.constraint(equalToConstant: 24).isActive = true
    controls.addArrangedSubview(button)
    return button
  }
  @objc func trim() {
    guard !working, player.canBeginTrimming else {
      NSSound.beep()
      return
    }
    player.player?.pause()
    working = true
    controls.isHidden = true
    player.beginTrimming { [weak self] result in
      Task { @MainActor in
        guard let self else { return }
        self.working = false
        self.controls.isHidden = false
        guard result == .okButton, let item = self.player.player?.currentItem else { return }
        let start = item.reversePlaybackEndTime.isNumeric ? item.reversePlaybackEndTime : .zero
        let end =
          item.forwardPlaybackEndTime.isNumeric ? item.forwardPlaybackEndTime : item.duration
        if start > .zero || end < item.duration {
          self.edited = CMTimeRange(start: start, end: end)
          self.shareButton.isEnabled = false
        } else {
          self.edited = nil
          self.shareButton.isEnabled = true
        }
      }
    }
  }
  @objc func done() {
    guard !working else { return }
    player.player?.pause()
    guard let edited else {
      window.close()
      return
    }
    working = true
    doneButton.title = "…"
    Task {
      do {
        try await MovieTrim.save(url, range: edited)
        working = false
        self.edited = nil
        window.close()
      } catch {
        working = false
        doneButton.title = "Done"
        NSApp.presentError(error)
      }
    }
  }
  @objc func share(_ sender: NSButton) {
    guard !working else { return }
    picker = NSSharingServicePicker(items: [url])
    picker?.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
  }
  @objc func trash() {
    guard !working else { return }
    do {
      try FileManager.default.trashItem(at: url, resultingItemURL: nil)
      edited = nil
      window.close()
    } catch { NSApp.presentError(error) }
  }
  @objc func closeEditor() { if windowShouldClose(window) { window.close() } }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard !working else { return false }
    guard edited != nil else { return true }
    let prompt = NSAlert()
    prompt.messageText = "Save changes to “\(url.lastPathComponent)”?"
    for title in ["Save", "Cancel", "Don’t Save"] { prompt.addButton(withTitle: title) }
    let choice = prompt.runModal()
    if choice == .alertFirstButtonReturn { done() }
    return choice == .alertThirdButtonReturn
  }
  func windowWillClose(_ notification: Notification) {
    player.player?.pause()
    observing = nil
    player.player = nil
    Self.editors.removeValue(forKey: url)
  }
}
