import AVFoundation
import AppKit

extension App {
  func options() -> NSMenu {
    let menu = NSMenu()
    let fm = FileManager.default
    let actionKey = command
    let savedAction = prefs.string(forKey: actionKey)
    let action: String?
    switch shortcutDestination {
    case .clipboard: action = "copy"
    case .disk: action = savedAction == "open" ? "open" : nil
    case nil: action = savedAction
    }
    func selectAction(_ value: String?) {
      shortcutDestination = nil
      prefs.set(value, forKey: actionKey)
      refresh()
    }
    menu.group("Save to")
    var custom = true
    for (name, dir) in [
      ("Desktop", FileManager.SearchPathDirectory.desktopDirectory),
      ("Documents", .documentDirectory), ("Downloads", .downloadsDirectory),
      ("Movies", .moviesDirectory),
    ] {
      let url = fm.urls(for: dir, in: .userDomainMask)[0]
      let matches = folder.standardizedFileURL.path == url.standardizedFileURL.path
      if matches { custom = false }
      menu.add(name, matches && action == nil) {
        prefs.set(url, forKey: "folder")
        selectAction(nil)
      }
    }
    if custom {
      menu.add(folder.lastPathComponent, action == nil) { selectAction(nil) }
    }
    if !isVideo { menu.add("Clipboard", action == "copy") { selectAction("copy") } }
    menu.add("Other Location…") {
      let previous = self.shortcutDestination
      self.hide()
      let panel = NSOpenPanel()
      panel.directoryURL = self.folder
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.canCreateDirectories = true
      panel.prompt = "Choose"
      NSApp.activate()
      if panel.runModal() == .OK, let url = panel.url {
        prefs.set(url, forKey: "folder")
        prefs.removeObject(forKey: actionKey)
        self.show()
      } else {
        self.show(destination: previous)
      }
    }
    menu.group("Timer")
    for n in [0, 5, 10] {
      menu.add(n == 0 ? "None" : "\(n) Seconds", prefs.integer(forKey: "delay") == n) {
        prefs.set(n, forKey: "delay")
      }
    }
    if isVideo {
      menu.group("Sound")
      menu.toggle("Record System Audio", "system")
      let mic = menu.submenu("Microphone")
      let id = prefs.string(forKey: "mic")
      mic.add("None", id == nil) { prefs.removeObject(forKey: "mic") }
      mic.add("System Default", id == "") { prefs.set("", forKey: "mic") }
      let devices = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
      ).devices
      for device in devices {
        mic.add(device.localizedName, id == device.uniqueID) {
          prefs.set(device.uniqueID, forKey: "mic")
        }
      }
    }
    menu.group("Capture Format")
    for (name, value) in [("SDR", false), ("HDR", true)] {
      menu.add(name, hdr == value) {
        prefs.set(value, forKey: "hdr")
        self.refresh()
      }
    }
    if isVideo {
      menu.toggle("Full Quality", "fullQuality")
      if prefs.bool(forKey: "fullQuality") {
        menu.addItem(.sectionHeader(title: "Native resolution · Up to 60 fps · Larger files"))
      } else {
        let compact = prefs.bool(forKey: "compact1080")
        let detail = prefs.bool(forKey: "detail2160")
        let resolution = menu.submenu("Resolution")
        for height in [2160, 1440, 1080] {
          resolution.add("Up to \(height)p", height == (compact ? 1080 : (detail ? 2160 : 1440))) {
            prefs.set(height == 1080, forKey: "compact1080")
            prefs.set(height == 2160, forKey: "detail2160")
          }
        }
        if hdr {
          let quality = menu.submenu("HDR Video Quality")
          let small = prefs.bool(forKey: "compactHDR")
          quality.add("Higher Quality", !small) { prefs.set(false, forKey: "compactHDR") }
          quality.add("Smaller File", small) { prefs.set(true, forKey: "compactHDR") }
        }
      }
    } else if !hdr {
      let image = menu.submenu("Image Format  ·  " + format.name)
      for f in StillFormat.allCases {
        image.add(
          f.name + (f == .heic ? "  ·  Small" : f == .png ? "  ·  Lossless" : ""), f == format
        ) { prefs.set(f.rawValue, forKey: "format") }
      }
    } else {
      menu.addItem(.sectionHeader(title: "HDR images use HEIC"))
    }
    menu.group("Options")
    menu.toggle("Show Floating Thumbnail", "thumbnail")
    menu.toggle("Remember Last Selection", "remember")
    if !isVideo { menu.toggle("Show Mouse Pointer", "pointer") }
    if isVideo { menu.toggle("Show Mouse Clicks", "clicks") }
    if kind == 1 { menu.toggle("Include Window Shadow", "shadow") }
    menu.add("Open After Saving", action == "open") {
      if action == "open" {
        selectAction(nil)
      } else {
        selectAction("open")
      }
    }
    return menu
  }
}
