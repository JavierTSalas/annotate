import AVFoundation
import CoreAudio
import CoreGraphics
import Foundation

/// What `annotate doctor` reports: permissions, displays, audio inputs and
/// video encoders. It asks for no permission and starts no capture.
public enum CaptureDoctor {
    public struct Display: Sendable, Codable, Equatable {
        public var id: UInt32
        public var main: Bool
        public var widthPx: Int
        public var heightPx: Int
        /// The video size after the long-edge cap.
        public var recordingSize: PixelSize
    }

    public struct AudioInput: Sendable, Codable, Equatable {
        public var id: String
        public var name: String
        public var isDefault: Bool
        /// Bluetooth inputs (AirPods) change the sample rate when they open.
        public var bluetooth: Bool
    }

    public struct Report: Sendable, Codable, Equatable {
        public var macosVersion: String
        public var screenRecording: String
        public var microphone: String
        public var displays: [Display]
        public var audioInputs: [AudioInput]
        public var encoders: [VideoEncoders.Encoder]
        public var recordingCodec: String?
        public var problems: [String]
        public var ok: Bool { problems.isEmpty }
    }

    public static func report(settings: RecordingSettings = .init()) -> Report {
        var problems: [String] = []

        let screen = CGPreflightScreenCaptureAccess() ? "granted" : "not granted"
        if screen != "granted" {
            problems.append("Screen Recording is not granted. Open System Settings > Privacy & Security > Screen & System Audio Recording.")
        }

        let microphone: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone = "granted"
        case .notDetermined: microphone = "not asked"
        case .denied: microphone = "denied"
        case .restricted: microphone = "restricted"
        @unknown default: microphone = "unknown"
        }
        if microphone == "denied" || microphone == "restricted" {
            problems.append("Microphone access is \(microphone). Track 2 will hold silence.")
        }

        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let displays = ids.prefix(Int(count)).map { id -> Display in
            let mode = CGDisplayCopyDisplayMode(id)
            let w = mode?.pixelWidth ?? CGDisplayPixelsWide(id)
            let h = mode?.pixelHeight ?? CGDisplayPixelsHigh(id)
            let capped = VideoSize.capped(width: w, height: h, maxLongEdge: settings.maxLongEdge)
            return Display(id: id, main: id == CGMainDisplayID(), widthPx: w, heightPx: h,
                           recordingSize: PixelSize(width: capped.width, height: capped.height))
        }
        if displays.isEmpty { problems.append("No display is connected.") }

        let session = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                                       mediaType: .audio, position: .unspecified)
        let defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID
        let inputs = session.devices.map {
            AudioInput(id: $0.uniqueID, name: $0.localizedName, isDefault: $0.uniqueID == defaultID,
                       bluetooth: $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBluetooth)
                           || $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBluetoothLE))
        }
        if inputs.isEmpty { problems.append("No microphone is connected. Track 2 will hold silence.") }

        let encoders = VideoEncoders.available()
        let codec = try? VideoEncoders.choose(from: settings.codecs)
        if codec == nil { problems.append("No HEVC or H.264 encoder is available.") }

        let v = ProcessInfo.processInfo.operatingSystemVersion
        if v.majorVersion < 26 { problems.append("Annotate needs macOS 26 or later.") }

        return Report(macosVersion: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)", screenRecording: screen,
                      microphone: microphone, displays: displays, audioInputs: inputs, encoders: encoders,
                      recordingCodec: codec?.rawValue, problems: problems)
    }
}
