import AnnotateCore
import AnnotateDrive
import AVFoundation
import UniformTypeIdentifiers

/// Plays a recording that is in Drive only. The player asks for byte ranges, and
/// only those come from Drive: the index of the file, then the minutes that the person watches.
final class DriveStream: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let asset: AVURLAsset
    private let cache: RangeCache
    private let queue = DispatchQueue(label: "annotate.drive-stream")
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// Called on the main thread when Drive does not answer, for example offline.
    @MainActor var onProblem: ((String) -> Void)?

    init(cache: RangeCache, file: String) {
        self.cache = cache
        // A scheme that AVFoundation does not know, so that it asks this object.
        var parts = URLComponents()
        parts.scheme = "annotate-drive"
        parts.host = "recording"
        parts.path = "/" + file
        asset = AVURLAsset(url: parts.url!)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.annotate.stream", isDirectory: true)
    }

    private struct Box: @unchecked Sendable { let request: AVAssetResourceLoadingRequest }

    func resourceLoader(_ loader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        let box = Box(request: request), cache = self.cache
        tasks[ObjectIdentifier(request)] = Task { [weak self] in
            let request = box.request
            if let info = request.contentInformationRequest {
                info.contentType = UTType.mpeg4Movie.identifier
                info.contentLength = cache.size
                info.isByteRangeAccessSupported = true
            }
            guard let want = request.dataRequest else { request.finishLoading(); return }
            var offset = want.requestedOffset
            let end = want.requestsAllDataToEndOfResource ? cache.size : min(cache.size, want.requestedOffset + Int64(want.requestedLength))
            do {
                while offset < end, !Task.isCancelled, !request.isCancelled {
                    let data = try await cache.read(offset: offset, length: end - offset)
                    if data.isEmpty { break }
                    await cache.prefetch(after: offset, blocks: 3)
                    want.respond(with: data)
                    offset += Int64(data.count)
                }
                if !request.isCancelled { request.finishLoading() }
            } catch {
                request.finishLoading(with: error)
                await self?.report(error)
            }
        }
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }

    @MainActor private func report(_ error: any Error) {
        onProblem?(DriveError.from(error).kind == .offline
                   ? "You are offline. This part of the recording is in Drive. The words and moments work."
                   : "Drive did not send this part of the recording. Try again, or download it.")
    }
}
