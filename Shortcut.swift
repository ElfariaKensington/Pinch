import Carbon.HIToolbox
// Run from Install.command or Restore.command. Change only the Screenshot toolbar entry.
import Foundation

let home = FileManager.default.homeDirectoryForCurrentUser
let fm = FileManager.default
let domain = "com.apple.symbolichotkeys" as CFString
let key = "AppleSymbolicHotKeys" as CFString
let file = home.appendingPathComponent("Library/Application Support/Pinch/Shortcut.plist")
let agent = home.appendingPathComponent("Library/LaunchAgents/local.pinch.capture.plist")
let app = home.appendingPathComponent("Applications/Pinch.app")
let change: [String: Any] = [
  "enabled": false,
  "value": ["type": "standard", "parameters": [53, 23, 1_179_648]] as [String: Any],
]
func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}
func preferences() -> [String: Any] {
  CFPreferencesAppSynchronize(domain)
  return CFPreferencesCopyAppValue(key, domain) as? [String: Any] ?? [:]
}
func write(_ value: [String: Any], to url: URL) throws {
  try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(
    to: url, options: .atomic)
}
func activate(_ keys: [String: Any]) throws {
  CFPreferencesSetAppValue(key, keys as CFDictionary, domain)
  guard CFPreferencesAppSynchronize(domain) else { fail("Unable to write keyboard shortcuts.") }
  let task = Process()
  task.executableURL = URL(
    fileURLWithPath:
      "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
  task.arguments = ["-u"]
  try task.run()
  task.waitUntilExit()
  guard task.terminationStatus == 0 else { fail("Keyboard settings did not reload.") }
}
func same(_ a: Any?, _ b: [String: Any]) -> Bool {
  guard let a = a as? NSDictionary else { return false }
  return a.isEqual(to: b)
}
var keys = preferences()
switch CommandLine.arguments.last {
case "install":
  if let current = keys["184"] as? [String: Any], let value = current["value"] as? [String: Any],
    let params = value["parameters"] as? [Int],
    params != [53, 23, 1_179_648] && params != [65535, 23, 1_179_648]
  {
    fail("The native Screenshot shortcut has been customized. It was left unchanged.")
  }
  if !fm.fileExists(atPath: file.path) {
    var backup: [String: Any] = ["version": 1]
    backup["original"] = keys["184"]
    try write(backup, to: file)
  }
  keys["184"] = change
  try activate(keys)
  guard same(preferences()["184"], change) else { fail("Shortcut verification failed.") }
case "login":
  try write(
    [
      "Label": "local.pinch.capture",
      "ProgramArguments": ["/usr/bin/open", "-g", app.path, "--args", "--background"],
      "RunAtLoad": true,
    ], to: agent)
case "restore":
  guard fm.fileExists(atPath: file.path) else {
    print("No saved shortcut to restore.")
    exit(0)
  }
  let backup =
    try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
    as! [String: Any]
  if same(keys["184"], change) {
    keys["184"] = backup["original"]
    try activate(keys)
  } else {
    print("The shortcut has since changed. Keeping the newer setting.")
  }
  if fm.fileExists(atPath: agent.path) { try fm.removeItem(at: agent) }
  try fm.removeItem(at: file)
  print("Restored the shortcut and removed Pinch from login.")
case "check":
  var array: Unmanaged<CFArray>?
  guard CopySymbolicHotKeys(&array) == noErr,
    let list = array?.takeRetainedValue() as? [[String: Any]]
  else { fail("No symbolic shortcuts returned.") }
  for entry in list
  where entry[kHISymbolicHotKeyCode as String] as? Int == kVK_ANSI_5
    && entry[kHISymbolicHotKeyModifiers as String] as? Int == cmdKey | shiftKey
  {
    print(
      "Native Screenshot toolbar enabled:",
      entry[kHISymbolicHotKeyEnabled as String] as? Bool ?? false)
  }
default: fail("Expected install, login, check or restore.")
}
