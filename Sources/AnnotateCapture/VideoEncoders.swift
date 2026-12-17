import CoreMedia
import Foundation
import VideoToolbox

/// The video encoders of this Mac.
public enum VideoEncoders {
    public struct Encoder: Sendable, Codable, Equatable {
        public var codec: String
        public var name: String
        public var hardware: Bool
    }

    /// Every HEVC and H.264 encoder that VideoToolbox lists.
    public static func available() -> [Encoder] {
        var list: CFArray?
        guard VTCopyVideoEncoderList(nil, &list) == noErr,
              let entries = list as? [[String: Any]] else { return [] }
        return entries.compactMap { entry in
            guard let type = (entry[kVTVideoEncoderList_CodecType as String] as? NSNumber)?.uint32Value,
                  let codec = codec(for: type) else { return nil }
            let name = entry[kVTVideoEncoderList_DisplayName as String] as? String
                ?? entry[kVTVideoEncoderList_EncoderName as String] as? String ?? "unknown"
            let hardware = (entry[kVTVideoEncoderList_IsHardwareAccelerated as String] as? Bool) ?? false
            return Encoder(codec: codec.rawValue, name: name, hardware: hardware)
        }
    }

    /// The first codec in `preferred` that has an encoder.
    public static func choose(from preferred: [VideoCodec]) throws -> VideoCodec {
        let present = Set(available().map(\.codec))
        // An empty list means VideoToolbox did not answer. Try the first codec
        // and let the writer report a real failure.
        if present.isEmpty, let first = preferred.first { return first }
        guard let codec = preferred.first(where: { present.contains($0.rawValue) }) else {
            throw CaptureError.encoderUnavailable(preferred.map(\.rawValue))
        }
        return codec
    }

    private static func codec(for type: UInt32) -> VideoCodec? {
        switch type {
        case kCMVideoCodecType_HEVC: return .hevc
        case kCMVideoCodecType_H264: return .h264
        default: return nil
        }
    }
}
