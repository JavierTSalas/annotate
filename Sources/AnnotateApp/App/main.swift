import AppKit

// Annotate runs as a menu bar app: no Dock icon, no main window.
let app = NSApplication.shared
AppRecording.register()
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)

// Launch handlers of the workstreams. One line for each workstream.
// L Meetings: offer to record when a meeting call starts.
MeetingCoordinator.install()
// E Integration: after a session ends, make the transcript, then sync.
PostSession.install()

app.run()
