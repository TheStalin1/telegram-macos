import Foundation
import PlatformServices

final class AvatarVideoExport {
    private let encoder: PlatformVideoEncoder

    init(codec: String, platform: PlatformServicing = Platform.current) throws {
        let h264 = codec == PlatformVideoEncoderConfiguration.h264
        let configuration = PlatformVideoEncoderConfiguration(width: 640, height: 640, codec: codec, averageBitRate: h264 ? 1500000 : nil, maximumKeyFrameInterval: h264 ? 3 : nil)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("tgs_\(UUID().uuidString).mp4")
        guard let encoder = platform.makeVideoEncoder(configuration, output: output) else { throw NSError(domain: "AvatarVideoExport", code: 1) }
        self.encoder = encoder
    }

    func start(queue: DispatchQueue, isCancelled: @escaping () -> Bool, next: @escaping () -> PlatformVideoEncoderFrame, completed: @escaping (String?) -> Void) {
        encoder.start(queue: queue, isCancelled: isCancelled, next: next, completed: completed)
    }

    func cancel() { encoder.cancel() }
}
