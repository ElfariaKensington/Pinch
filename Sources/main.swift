import AppKit

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = App()
  app.setActivationPolicy(.accessory)
  app.delegate = delegate
  withExtendedLifetime(delegate) { app.run() }
}
