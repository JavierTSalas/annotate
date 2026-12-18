import AppKit
import Darwin

/// Lets Annotate set the cursor while another app is active.
///
/// The window server gives the cursor to the active app. Annotate is a menu bar app
/// (`LSUIElement`) and its overlay is a non-activating panel, so that the meeting app
/// keeps the keyboard. Without this, `NSCursor.set()` from the overlay is ignored and
/// the pen shows the arrow of the app below. The connection property
/// `SetsCursorInBackground` is the switch that the window server reads for this.
/// The symbols are private, so they are looked up at run time: if a macOS release
/// drops them, the pen keeps working with the system cursor.
@MainActor
enum BackgroundCursor {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private(set) static var enabled = false

    /// Call once at launch. Returns true when the window server accepted the property.
    @discardableResult
    static func enable() -> Bool {
        if enabled { return true }
        guard let handle = dlopen(nil, RTLD_NOW),
              let connSym = dlsym(handle, "_CGSDefaultConnection") ?? dlsym(handle, "CGSMainConnectionID"),
              let setSym = dlsym(handle, "CGSSetConnectionProperty") else { return false }
        let connection = unsafeBitCast(connSym, to: MainConnection.self)()
        let set = unsafeBitCast(setSym, to: SetProperty.self)
        enabled = set(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
        return enabled
    }
}
