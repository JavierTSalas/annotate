import AVFoundation
import CoreAudio
import CoreMedia
import Foundation

/// System audio from a Core Audio process tap (macOS 14.2 or later).
///
/// A real Mac showed that ScreenCaptureKit gives exact zeros for apps that
/// already played sound when the stream started (Chrome in a Meet call,
/// `afplay`), with either display filter. A global tap does not depend on a
/// ScreenCaptureKit filter: it hears every process except Annotate.
///
/// Steps, as in Apple's sample "Capturing system audio with Core Audio taps":
/// a `CATapDescription` (stereo mixdown of all processes but this one), a
/// private aggregate device that holds the tap and the default output device,
/// and an IO proc that reads the tap as input. Buffers carry host time, the
/// same clock as the video.
///
/// Needs `NSAudioCaptureUsageDescription` in the app's Info.plist. The system
/// asks for "System Audio Recording" the first time the device starts.
final class SystemAudioTap: @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var format: AVAudioFormat?
    private let queue = DispatchQueue(label: "annotate.capture.tap", qos: .userInteractive)

    /// Starts the tap. `handler` gets each buffer on a private queue.
    func start(handler: @escaping @Sendable (CMSampleBuffer) -> Void) throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.ownProcessObjects())
        description.uuid = UUID()
        description.name = "Annotate system audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), "create the process tap")
        tapID = tap

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd), "read the tap format")
        guard let format = AVAudioFormat(streamDescription: &asbd) else {
            stop()
            throw CaptureError.writer("tap format not supported")
        }
        self.format = format

        let outputUID = try Self.defaultOutputUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Annotate system audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        var device = AudioObjectID(kAudioObjectUnknown)
        do {
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device), "create the aggregate device")
        } catch {
            stop()
            throw error
        }
        aggregateID = device

        var proc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, input, inputTime, _, _ in
            let hostTime = inputTime.pointee.mHostTime
            guard hostTime != 0,
                  let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil),
                  pcm.frameLength > 0 else { return }
            let time = CMClockMakeHostTimeFromSystemUnits(hostTime)
            // `sampleBuffer(from:)` copies the samples, so the HAL may reuse
            // its buffer after this block returns.
            if let sample = try? AudioBuffers.sampleBuffer(from: pcm, presentationTime: time) {
                handler(sample)
            }
        }
        do {
            try check(status, "create the IO proc")
            procID = proc
            try check(AudioDeviceStart(device, proc), "start the aggregate device")
        } catch {
            stop()
            throw error
        }
    }

    /// Stops and removes the device and the tap. Safe to call twice.
    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }

    // MARK: Helpers

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else { throw CaptureError.writer("system audio tap: cannot \(step) (\(status))") }
    }

    /// The Core Audio process objects of Annotate, so the tap leaves out its
    /// own sounds. Empty when Annotate plays nothing yet; that is fine.
    static func ownProcessObjects() -> [AudioObjectID] {
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        guard status == noErr, object != kAudioObjectUnknown else { return [] }
        return [object]
    }

    static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr, device != kAudioObjectUnknown else {
            throw CaptureError.writer("system audio tap: no default output device (\(status))")
        }
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioDevicePropertyDeviceUID
        status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid)
        guard status == noErr, let uid else {
            throw CaptureError.writer("system audio tap: no output device UID (\(status))")
        }
        return uid.takeRetainedValue() as String
    }
}

/// A live level of all system audio but Annotate's own, for onboarding and
/// settings. `start` triggers the System Audio Recording prompt the first
/// time. A level above zero is the proof of access: without the permission
/// macOS gives the tap exact zeros, with no error.
public final class SystemAudioMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var tap: SystemAudioTap?
    private var lastReport: UInt64 = 0
    private var peak: Float = 0

    public init() {}

    /// Starts a global tap. `onLevel` gets the peak (0...1) of the last
    /// interval about 20 times a second, on a private queue.
    public func start(onLevel: @escaping @Sendable (Float) -> Void) throws {
        stop()
        let newTap = SystemAudioTap()
        try newTap.start { [weak self] sample in
            guard let self else { return }
            let level = Self.peak(of: sample)
            let now = DispatchTime.now().uptimeNanoseconds
            let report: Float? = self.lock.withLock {
                self.peak = max(self.peak, level)
                guard now - self.lastReport >= 50_000_000 else { return nil }
                self.lastReport = now
                defer { self.peak = 0 }
                return self.peak
            }
            if let report { onLevel(min(1, report)) }
        }
        lock.withLock { tap = newTap }
    }

    /// Stops the tap. Safe to call twice.
    public func stop() {
        let old = lock.withLock { () -> SystemAudioTap? in
            defer { tap = nil }
            return tap
        }
        old?.stop()
    }

    deinit { stop() }

    static func peak(of sample: CMSampleBuffer) -> Float {
        guard let pcm = try? AudioBuffers.pcmBuffer(from: sample), let data = pcm.floatChannelData else { return 0 }
        var peak: Float = 0
        for c in 0..<Int(pcm.format.channelCount) {
            for i in 0..<Int(pcm.frameLength) { peak = max(peak, abs(data[c][i])) }
        }
        return peak
    }
}
