import AVFoundation
import Observation

/// The microphone level from 0 to 1, for the onboarding waveform. Runs only while the step shows.
@MainActor @Observable
final class MicLevelMonitor {
    private(set) var level: Double = 0
    @ObservationIgnored private var engine: AVAudioEngine?

    func start() {
        guard engine == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { @Sendable [weak self] buffer, _ in
            guard let samples = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            guard n > 0 else { return }
            var sum: Float = 0
            for i in 0..<n { sum += samples[i] * samples[i] }
            let rms = Double((sum / Float(n)).squareRoot())
            // -50 dB to 0 dB maps to 0 to 1.
            let db = 20 * log10(max(rms, 1e-6))
            let value = min(1, max(0, (db + 50) / 50))
            Task { @MainActor in
                guard let self else { return }
                self.level = self.level * 0.6 + value * 0.4
            }
        }
        do {
            try engine.start()
            self.engine = engine
        } catch {
            input.removeTap(onBus: 0)
        }
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        level = 0
    }
}
