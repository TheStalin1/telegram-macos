import Foundation
import PlatformServices
import LoomAppKit
import LoomCore
import LoomGeometry
import TelegramMedia
import TelegramMediaImages
import SwiftSignalKit

private final class EditedAvatarVideoExport {
    static let queue = Queue(name: "org.telegram.edited-avatar-export")
    private let cancelled = Atomic(value: false)
    private let files = AvatarVideoFiles()
    private let subscriber: Subscriber<VideoAvatarGeneratorState, NoError>
    private var exportSession: PlatformVideoAssetExport?
    private var timer: SwiftSignalKit.Timer?
    private var started = false
    private var finished = false

    init(subscriber: Subscriber<VideoAvatarGeneratorState, NoError>) {
        self.subscriber = subscriber
    }

    deinit {
        self.timer?.invalidate()
        self.exportSession?.cancel()
        self.files.removeUnclaimed()
    }

    func start(composition: PlatformVideoEditComposition, range: EditedAvatarVideoRange) {
        guard !self.started, !self.finished else { return }
        self.started = true
        guard !self.cancelled.with({ $0 }),
              let exportSession = composition.export(to: URL(fileURLWithPath: files.videoPath), from: range.start, to: range.end, maximumBytes: 2 * 1024 * 1024) else {
            self.finish(keyFrame: nil, duration: nil)
            return
        }
        self.exportSession = exportSession
        guard let image = composition.thumbnail(at: range.thumbnailTime, maximumSize: CGSize(width: 640, height: 640))?.cgImage,
              writeCachedImage(image, to: URL(fileURLWithPath: self.files.thumbnailPath), quality: 0.3), !self.cancelled.with({ $0 }) else {
            self.finish(keyFrame: nil, duration: nil)
            return
        }
        self.subscriber.putNext(.start(thumb: self.files.thumbnailPath))
        guard !self.cancelled.with({ $0 }) else {
            self.finish(keyFrame: nil, duration: nil)
            return
        }
        let timer = SwiftSignalKit.Timer(timeout: 0.05, repeat: true, completion: { [weak self] in
            guard let self, !self.finished, !self.cancelled.with({ $0 }), let progress = self.exportSession?.progress, progress.isFinite else { return }
            self.subscriber.putNext(.progress(min(1, max(0, progress))))
        }, queue: Self.queue)
        self.timer = timer
        timer.start()
        let files = self.files
        exportSession.start { [weak self, files] duration in
            Self.queue.async {
                guard let self else {
                    files.removeUnclaimed()
                    return
                }
                guard !self.finished else {
                    files.removeUnclaimed()
                    return
                }
                self.finish(keyFrame: range.keyFrame, duration: duration)
            }
        }
    }

    private func finish(keyFrame: Double?, duration: Double?) {
        guard !self.finished else { return }
        self.finished = true
        self.timer?.invalidate()
        self.timer = nil
        if let duration, duration.isFinite, duration > 0, !self.cancelled.with({ $0 }) {
            let keyFrame = keyFrame.map { max(0, min($0, duration - 0.05)) }
            self.exportSession = nil
            self.files.transfer()
            self.subscriber.putNext(.complete(thumb: self.files.thumbnailPath, video: self.files.videoPath, keyFrame: keyFrame))
            self.subscriber.putCompletion()
        } else {
            self.exportSession?.cancel()
            self.exportSession = nil
            self.files.removeUnclaimed()
            if !self.cancelled.with({ $0 }) {
                self.subscriber.putNext(.error)
                self.subscriber.putCompletion()
            }
        }
    }

    func cancel() {
        _ = self.cancelled.swap(true)
        Self.queue.async {
            self.finish(keyFrame: nil, duration: nil)
        }
    }
}

func generateEditedAvatarVideo(duration: Double, composition: PlatformVideoEditComposition, leftTrim: Double, rightTrim: Double, keyFrame: Double?) -> Signal<VideoAvatarGeneratorState, NoError> {
    return Signal { subscriber in
        let operation = EditedAvatarVideoExport(subscriber: subscriber)
        EditedAvatarVideoExport.queue.justDispatch {
            guard let range = EditedAvatarVideoRange(duration: duration, leftTrim: leftTrim, rightTrim: rightTrim, keyFrame: keyFrame) else {
                subscriber.putNext(.error)
                subscriber.putCompletion()
                return
            }
            operation.start(composition: composition, range: range)
        }
        return ActionDisposable {
            operation.cancel()
        }
    }
}

final class EditedAvatarVideo {
    let duration: Double
    let renderSize: CGSize
    private let source: PlatformVideoEditingSource
    private let geometry: EditedAvatarVideoGeometry

    init?(path: String) {
        guard let source = Platform.current.videoEditingSource(url: URL(fileURLWithPath: path)),
              canStartAvatarVideo(duration: source.duration) else { return nil }
        let t = source.preferredTransform
        guard let geometry = EditedAvatarVideoGeometry(naturalSize: LoomSize(source.naturalSize), transform: LoomTransform(a: t.m11, b: t.m12, c: t.m21, d: t.m22, tx: t.tX, ty: t.tY)),
              let composition = Self.composition(source, geometry) else { return nil }
        self.source = source
        self.geometry = geometry
        duration = source.duration
        renderSize = geometry.size.cgSize
        source.preparePlayback(composition: composition)
    }

    func playerLayer() -> LoomSizedLayer? {
        guard let layer = source.macPreviewLayer else { return nil }
        return LoomSizedLayer(layer: layer) { _ in }
    }

    func seek(to position: Double, in trim: VideoAvatarTrim) -> Double? {
        guard let range = range(trim, keyFrame: position) else { return nil }
        source.seek(to: range.thumbnailTime, end: range.end)
        return range.thumbnailTime.seconds
    }

    func play(progress: @escaping (Double) -> Void, ended: @escaping () -> Void) {
        source.play(progress: progress, ended: ended)
    }

    func stop() { source.stop() }

    func thumbnails(crop: VideoAvatarCrop, count: Int, tile: Double) -> Signal<([LoomPixelImage], Bool), NoError>? {
        guard let preview = composition(crop)?.macPreview else { return nil }
        return generateVideoScrubberThumbs(for: preview.asset, composition: preview.composition, size: CGSize(width: tile, height: tile), count: count, gradually: true, blur: true)
    }

    func preview(at frame: Double, in trim: VideoAvatarTrim, crop: VideoAvatarCrop, small: Double) -> Signal<(LoomPixelImage?, LoomPixelImage?), NoError>? {
        guard let preview = composition(crop)?.macPreview, let range = range(trim, keyFrame: frame) else { return nil }
        return generateVideoAvatarPreview(for: preview.asset, composition: preview.composition, highSize: crop.rect.size, lowSize: CGSize(width: small, height: small), at: range.thumbnailTime.seconds)
    }

    func export(crop: VideoAvatarCrop, trim: VideoAvatarTrim, frame: Double?) -> Signal<VideoAvatarGeneratorState, NoError>? {
        guard let composition = composition(crop), range(trim, keyFrame: frame) != nil else { return nil }
        return generateEditedAvatarVideo(duration: duration, composition: composition, leftTrim: trim.start, rightTrim: trim.end, keyFrame: frame)
    }

    private func composition(_ crop: VideoAvatarCrop) -> PlatformVideoEditComposition? {
        guard let cropped = geometry.cropped(selection: LoomRect(crop.rect), viewSize: LoomSize(crop.size)) else { return nil }
        return Self.composition(source, cropped)
    }

    private static func composition(_ source: PlatformVideoEditingSource, _ geometry: EditedAvatarVideoGeometry) -> PlatformVideoEditComposition? {
        let t = geometry.transform
        return source.composition(size: geometry.size.cgSize, transform: AffineTransform(m11: t.a, m12: t.b, m21: t.c, m22: t.d, tX: t.tx, tY: t.ty))
    }

    private func range(_ trim: VideoAvatarTrim, keyFrame: Double?) -> EditedAvatarVideoRange? {
        EditedAvatarVideoRange(duration: duration, leftTrim: trim.start, rightTrim: trim.end, keyFrame: keyFrame)
    }
}
