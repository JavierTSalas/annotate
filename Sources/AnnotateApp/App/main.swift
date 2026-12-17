import AppKit

// Annotate runs as a menu bar app: no Dock icon, no main window.
let app = NSApplication.shared
AppRecording.register()
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
