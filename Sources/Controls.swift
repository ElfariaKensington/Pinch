import AVFoundation
import AppKit
import Carbon.HIToolbox

let prefs = UserDefaults.standard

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
  @discardableResult func bind(_ id: UInt32, _ key: Int, _ mods: Int) -> Bool {
    guard handler != nil else { return false }
    release(id)
    var ref: EventHotKeyRef?
    let code = RegisterEventHotKey(
      UInt32(key), UInt32(mods), EventHotKeyID(signature: 0x504E_4348, id: id),
      GetApplicationEventTarget(), id == 1 ? UInt32(kEventHotKeyExclusive) : 0, &ref)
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
