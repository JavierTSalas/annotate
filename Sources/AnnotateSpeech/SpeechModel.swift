#if os(macOS)
import AnnotateCore
import FluidAudio
import Foundation

/// How far a download is.
public struct SpeechModelProgress: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// Asks the host which files there are.
        case starting
        case downloading
        /// Every file is here. The Neural Engine gets it ready, once.
        case preparing
    }

    public var phase: Phase
    /// 0 to 1, of the bytes.
    public var fraction: Double

    public init(_ phase: Phase, fraction: Double) {
        self.phase = phase
        self.fraction = min(max(fraction, 0), 1)
    }
}

/// A speech model that the person can download and remove. Tests use a fake.
public protocol SpeechModelInstalling: Sendable {
    /// What the download weighs, for the button.
    var downloadBytes: Int64 { get }
    func isInstalled() -> Bool
    /// The space that the files take now, a stopped download included.
    func bytesOnDisk() -> Int64
    /// Only ever called for a click, or for `annotate transcribe --prepare`.
    func download(progress: @escaping @Sendable (SpeechModelProgress) -> Void) async throws
    func remove() async throws
}

/// The files of Parakeet Ultra.
///
/// Nothing downloads unless `download` runs. FluidAudio would fetch a missing or broken
/// model by itself when it loads one, so it stays in its offline mode except inside
/// `download`, and the model loads with `loadLocal`, which has no network code.
public struct ParakeetModel: SpeechModelInstalling {
    public static let name = "Parakeet Ultra"
    public static let host = "huggingface.co"
    public static let repository = "FluidInference/parakeet-ultra-coreml"
    /// Where the model comes from, for the pages that offer it and for the docs.
    public static let source = "huggingface.co/FluidInference"
    /// The exact files that were tested. A later change on the host does not reach the app.
    static let revision = "95eaa59a39d4394f047a4dc5cce480388a60d1b6"
    /// The licence asks for this line.
    public static let credit = "Parakeet Ultra by Moondream, made from NVIDIA Parakeet TDT 0.6B v3. License CC BY 4.0. Core ML version by Fluid Inference."

    /// The folder of the speech models.
    public let root: URL
    /// The folder of this model. FluidAudio sets its name.
    public var folder: URL { root.appendingPathComponent(Repo.parakeetUltra.folderName, isDirectory: true) }
    public let downloadBytes: Int64 = 632_000_000

    public init(root: URL = ParakeetModel.defaultRoot) { self.root = root }

    /// `<support>/speech-models`.
    public static var defaultRoot: URL {
        let env = ProcessInfo.processInfo.environment["ANNOTATE_SUPPORT_DIR"]
        let support = env.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? AnnotateSettings.supportDirectory
        return support.appendingPathComponent("speech-models", isDirectory: true)
    }

    /// The model needs Apple silicon, and a language that it knows.
    public static func canRun(locale: String?) -> Bool { SystemInfo.isAppleSilicon && ParakeetRecognizer.language(locale) != nil }

    /// True when every file is here and whole. A stopped download is not.
    public func isInstalled() -> Bool { AsrModels.modelsExist(at: folder, version: .ultra) }

    public func bytesOnDisk() -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var sum: Int64 = 0
        for case let url as URL in files {
            guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            sum += Int64(v.totalFileAllocatedSize ?? 0)
        }
        return sum
    }

    /// Safe to call again: whole files stay, and a stopped file goes on from its last byte.
    public func download(progress: @escaping @Sendable (SpeechModelProgress) -> Void) async throws {
        try checkSpace()
        // Always the official host and the tested files. A variable of a shell must not change that.
        ModelRegistry.baseURL = "https://" + Self.host
        ModelRegistry.revisionOverrides = [Self.repository: Self.revision]
        progress(SpeechModelProgress(.starting, fraction: 0))
        ModelHub.offlineMode = false
        defer { ModelHub.offlineMode = true }
        do {
            try await ModelHub.download(.parakeetUltra, to: root) { p in
                // FluidAudio keeps the second half of its scale for the compile step.
                if case .downloading = p.phase { progress(SpeechModelProgress(.downloading, fraction: p.fractionCompleted * 2)) }
            }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw TranscriptionError.modelDownloadFailed(error.localizedDescription)
        }
        try Task.checkCancellation()
        guard isInstalled() else { throw TranscriptionError.modelDownloadFailed("Some files did not arrive. Try again.") }
        // The first load compiles for the Neural Engine. Do it now, not at the first transcript.
        progress(SpeechModelProgress(.preparing, fraction: 1))
        await ParakeetEngine.shared.unload()
        _ = try await ParakeetEngine.shared.manager(folder)
    }

    /// It can be downloaded again at any time.
    public func remove() async throws {
        await ParakeetEngine.shared.unload()
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    /// The files, and the same again for what macOS keeps when it compiles them.
    private func checkSpace() throws {
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path), place.path != "/" { place.deleteLastPathComponent() }
        guard let free = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage else { return }
        let need = 2 * downloadBytes - bytesOnDisk()
        if free < need {
            let f = ByteCountFormatter(); f.countStyle = .file
            throw TranscriptionError.modelDownloadFailed("It needs \(f.string(fromByteCount: need)) of free space. This Mac has \(f.string(fromByteCount: free)).")
        }
    }
}
#endif
