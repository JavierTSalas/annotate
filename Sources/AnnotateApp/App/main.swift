import AppKit

// Annotate is a regular app: a Dock icon and a menu bar while it is in front,
// and the status item in the menu bar at all times.
let app = NSApplication.shared
AppRecording.register()
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)

// Launch handlers of the workstreams. One line for each workstream.
// L Meetings: offer to record when a meeting call starts.
MeetingCoordinator.install()
// E Integration: after a session ends, make the transcript, then sync.
PostSession.install()
// O Notices: banners, toasts, the moment tick and the words watch.
NoticeCenter.install()

app.run()
