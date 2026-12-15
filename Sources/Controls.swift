import AVFoundation
import AppKit
import Carbon.HIToolbox

let prefs = UserDefaults.standard

// macOS stores Services key equivalents as modifier symbols followed by a
// character. Resolve the character with the active layout, including symbols
// whose physical key differs between layouts.
struct ServiceKey: Hashable {
  let code: Int
  let modifiers: Int

  init(code: Int, modifiers: Int) {
    self.code = code
    self.modifiers = modifiers
  }

  init?(_ equivalent: String, resolve: (Character) -> Int?) {
    guard let last = equivalent.last else { return nil }
    var flags = 0
    for symbol in equivalent.dropLast() {
      switch symbol {
      case "@": flags |= cmdKey
      case "^": flags |= controlKey
      case "~": flags |= optionKey
      case "$": flags |= shiftKey
      default: return nil
      }
    }
    if last.isUppercase { flags |= shiftKey }
    // Never register an ordinary typing key system-wide.
    guard flags & (cmdKey | controlKey | optionKey) != 0,
      let character = last.lowercased().first, let key = resolve(character)
    else { return nil }
    code = key
    modifiers = flags
  }

  static func keyCode(_ character: Character) -> Int? {
    let special: [Character: Int] = [
      " ": kVK_Space, "\r": kVK_Return, "\t": kVK_Tab, "\u{1b}": kVK_Escape,
      "\u{7f}": kVK_Delete, "\u{f700}": kVK_UpArrow, "\u{f701}": kVK_DownArrow,
      "\u{f702}": kVK_LeftArrow, "\u{f703}": kVK_RightArrow,
    ]
    if let code = special[character] { return code }
    if let scalar = character.unicodeScalars.first, (0xf704...0xf717).contains(scalar.value) {
      let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
      ]
      return functionKeys[Int(scalar.value - 0xf704)]
    }
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
    return withExtendedLifetime(source) {
      guard let bytes = CFDataGetBytePtr(data) else { return nil }
      let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
      let keyboard = UInt32(LMGetKbdType())
      var buffer = [UniChar](repeating: 0, count: 8)
      // Prefer the base key to a shifted symbol or a numeric keypad duplicate.
      for shift in [0, shiftKey] {
        for code in 0..<128 where !(65...92).contains(code) {
          var state: UInt32 = 0
          var count = 0
          let result = UCKeyTranslate(
            layout, UInt16(code), UInt16(kUCKeyActionDisplay), UInt32(shift >> 8), keyboard,
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &state, buffer.count, &count, &buffer)
          if result == noErr, count == 1, let scalar = UnicodeScalar(buffer[0]),
            Character(scalar) == character { return code }
        }
      }
      return nil
    }
  }
}

struct ServiceBinding: Equatable {
  let key: ServiceKey
  let action: String

  private static let defaults: [String: ServiceKey] = [
    "clipboard:0": ServiceKey(code: kVK_ANSI_3, modifiers: cmdKey | shiftKey),
    "clipboard:2": ServiceKey(code: kVK_ANSI_4, modifiers: cmdKey | shiftKey),
    "disk:0": ServiceKey(code: kVK_ANSI_3, modifiers: cmdKey | controlKey | shiftKey),
    "disk:2": ServiceKey(code: kVK_ANSI_4, modifiers: cmdKey | controlKey | shiftKey),
  ]

  // Match only the current bundle's declared Services. Old names may still
  // have assignments in the user's settings after an upgrade.
  static func configured(
    bundleID: String, services: [[String: Any]], status: [String: [String: Any]],
    resolve: (Character) -> Int? = ServiceKey.keyCode
  ) -> [UInt32: ServiceBinding] {
    var result = [UInt32: ServiceBinding]()
    var claimed = Set<ServiceKey>()
    var fallback = [UInt32: ServiceBinding]()
    for (index, service) in services.enumerated() {
      guard let name = (service["NSMenuItem"] as? [String: String])?["default"],
        let message = service["NSMessage"] as? String, message == "openPinchMode",
        let action = service["NSUserData"] as? String
      else { continue }
      let id = UInt32(10 + index)
      let setting = status["\(bundleID) - \(name) - \(message)"]
      let presentation = setting?["presentation_modes"] as? [String: Any]
      if presentation?["ServicesMenu"] as? Bool == false { continue }
      // An explicitly cleared shortcut must stay unassigned.
      if setting?["key_equivalent"] == nil {
        if let key = defaults[action] {
          fallback[id] = ServiceBinding(key: key, action: action)
        }
        continue
      }
      guard let equivalent = setting?["key_equivalent"] as? String,
        let key = ServiceKey(equivalent, resolve: resolve),
        !(key.code == kVK_Escape && key.modifiers == (cmdKey | controlKey)),
        !(key.code == kVK_ANSI_5 && key.modifiers == (cmdKey | shiftKey)),
        claimed.insert(key).inserted
      else { continue }
      result[id] = ServiceBinding(key: key, action: action)
    }
    // User assignments take priority even when they appear later in the plist.
    for (id, binding) in fallback where !claimed.contains(binding.key) {
      result[id] = binding
    }
    return result
  }
}

final class HotKeys {
  private var refs: [UInt32: EventHotKeyRef] = [:]
  private var handler: EventHandlerRef?
  var pressed: ((UInt32) -> Void)?
  init() {
    var event = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, evt, ctx in
        guard let ctx else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        let status = GetEventParameter(
          evt, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &id)
        guard status == noErr, id.signature == 0x504E_4348 else {
          return OSStatus(eventNotHandledErr)
        }
        let keys = Unmanaged<HotKeys>.fromOpaque(ctx).takeUnretainedValue()
        let key = id.id
        DispatchQueue.main.async { [weak keys] in keys?.pressed?(key) }
        return noErr
      }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
  }
  private(set) var services = [UInt32: ServiceBinding]()

  func updateServices(_ requested: [UInt32: ServiceBinding]) {
    // Release changed assignments first so two shortcuts can swap keys.
    for (id, old) in services where requested[id] != old {
      release(id)
      services.removeValue(forKey: id)
    }
    for (id, binding) in requested where services[id] == nil {
      if bind(id, binding.key.code, binding.key.modifiers, exclusive: true) {
        services[id] = binding
      }
    }
  }

  @discardableResult func bind(
    _ id: UInt32, _ key: Int, _ mods: Int, exclusive: Bool = false
  ) -> Bool {
    guard handler != nil else { return false }
    release(id)
    var ref: EventHotKeyRef?
    let code = RegisterEventHotKey(
      UInt32(key), UInt32(mods), EventHotKeyID(signature: 0x504E_4348, id: id),
      GetApplicationEventTarget(), exclusive ? UInt32(kEventHotKeyExclusive) : 0, &ref)
    guard code == noErr, let ref else { return false }
    refs[id] = ref
    return true
  }
  deinit {
    for ref in refs.values { UnregisterEventHotKey(ref) }
    if let handler { RemoveEventHandler(handler) }
  }
  func release(_ id: UInt32) {
    if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
  }
}

final class ActionItem: NSMenuItem {
  var handler: () -> Void
  init(_ title: String, _ checked: Bool = false, _ action: @escaping () -> Void) {
    handler = action
    super.init(title: title, action: #selector(invoke), keyEquivalent: "")
    target = self
    state = checked ? .on : .off
  }
  required init(coder: NSCoder) { fatalError() }
  @objc func invoke() { handler() }
}
extension NSMenu {
  func add(_ name: String, _ checked: Bool = false, action: @escaping () -> Void) {
    addItem(ActionItem(name, checked, action))
  }
  func group(_ name: String) {
    if !items.isEmpty { addItem(.separator()) }
    addItem(.sectionHeader(title: name))
  }
  func submenu(_ name: String) -> NSMenu {
    let sub = NSMenu(title: name)
    let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
    item.submenu = sub
    addItem(item)
    return sub
  }
  func toggle(_ title: String, _ key: String) {
    add(title, prefs.bool(forKey: key)) { prefs.set(!prefs.bool(forKey: key), forKey: key) }
  }
}
