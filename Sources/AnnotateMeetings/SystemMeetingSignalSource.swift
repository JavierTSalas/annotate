import AnnotateCore
import AppKit
import CoreAudio
import CoreGraphics
import Foundation

/// Reads meeting signals from this Mac.
///
/// - Window titles: `CGWindowListCopyWindowInfo`. macOS returns titles of
///   other apps only with the Screen Recording permission, which Annotate
///   already needs to record. Without it the titles are empty and no
///   meeting is found.
/// - Microphone use: the Core Audio process list (macOS 14 or later). It
///   needs no permission. It tells which processes record from an input
///   device now.
///
/// No browser extension, no Apple Events and no network.
public struct SystemMeetingSignalSource: MeetingSignalSource {
    public init() {}

    public func snapshot() async -> MeetingSnapshot {
        MeetingSnapshot(atMs: MonotonicClock.nowMs(),
                        signals: Self.windowSignals(),
                        microphoneUsers: MicrophoneActivity.processesRecording())
    }

    /// One signal for each titled, normal window of a browser or a meeting app.
    public static func windowSignals(relevantTo providers: [any MeetingProvider] = MeetingProviders.all) -> [MeetingSignal] {
        let native = Set(providers.flatMap(\.nativeAppBundleIDs))
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        var bundleByPID: [pid_t: String] = [:]
        var nameByPID: [pid_t: String] = [:]
        var out: [MeetingSignal] = []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let title = info[kCGWindowName as String] as? String, !title.isEmpty else { continue }
            if bundleByPID[pid] == nil {
                let app = NSRunningApplication(processIdentifier: pid)
                bundleByPID[pid] = app?.bundleIdentifier ?? ""
                nameByPID[pid] = app?.localizedName
            }
            guard let bundle = bundleByPID[pid], !bundle.isEmpty,
                  BrowserCatalog.isBrowser(bundle) || native.contains(bundle) else { continue }
            let windowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            out.append(MeetingSignal(kind: .window, appBundleID: bundle, appName: nameByPID[pid], title: title,
                                     windowID: windowID))
        }
        return out
    }
}

/// Which processes record from a microphone now.
public enum MicrophoneActivity {
    /// Bundle ids of processes with a running input. Nil when Core Audio
    /// cannot tell.
    public static func processesRecording() -> [String]? {
        guard let ids = processObjects() else { return nil }
        var out: [String] = []
        for id in ids where isRunningInput(id) {
            if let bundle = bundleID(of: id), !bundle.isEmpty {
                out.append(bundle)
            } else if let pid = pid(of: id), let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
                out.append(bundle)
            }
        }
        return out.sorted()
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func processObjects() -> [AudioObjectID]? {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: count)
        let status = ids.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(system, &addr, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else { return nil }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func isRunningInput(_ id: AudioObjectID) -> Bool {
        var addr = address(kAudioProcessPropertyIsRunningInput)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value)
        return status == noErr && value != 0
    }

    private static func pid(of id: AudioObjectID) -> pid_t? {
        var addr = address(kAudioProcessPropertyPID)
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func bundleID(of id: AudioObjectID) -> String? {
        var addr = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
