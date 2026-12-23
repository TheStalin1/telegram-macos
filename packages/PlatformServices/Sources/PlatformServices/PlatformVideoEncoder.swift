import Foundation

public struct PlatformVideoTime: Equatable {
    public let ticks: Int64
    public let timescale: Int32

    public init(ticks: Int64, timescale: Int32) {
        (self.ticks, self.timescale) = (ticks, timescale)
    }

    public init?(seconds: Double, timescale: Int32) {
        let rounded = (seconds * Double(timescale)).rounded()
        guard timescale > 0, let ticks = Int64(exactly: rounded) else { return nil }
        self.init(ticks: ticks, timescale: timescale)
    }

    public var seconds: Double { Double(ticks) / Double(timescale) }
    public var isValid: Bool { timescale > 0 && ticks >= 0 }

    public func precedes(_ other: Self) -> Bool {
        guard isValid, other.isValid else { return false }
        let a = ticks.multipliedFullWidth(by: Int64(other.timescale))
        let b = other.ticks.multipliedFullWidth(by: Int64(timescale))
        return a.high < b.high || (a.high == b.high && a.low < b.low)
    }
}

public struct PlatformVideoEncoderConfiguration {
    public static let h264 = "avc1"
    public let width: Int
    public let height: Int
    public let codec: String
    public var averageBitRate: Int?
    public var maximumKeyFrameInterval: Int?

    public init(width: Int, height: Int, codec: String = Self.h264, averageBitRate: Int? = nil, maximumKeyFrameInterval: Int? = nil) {
        (self.width, self.height, self.codec) = (width, height, codec)
        (self.averageBitRate, self.maximumKeyFrameInterval) = (averageBitRate, maximumKeyFrameInterval)
    }
}

public enum PlatformVideoEncoderFrame {
    case frame(PlatformImage, PlatformVideoTime)
    case finished(PlatformVideoTime)
    case failed
}

public protocol PlatformVideoEncoder: AnyObject {
    func start(queue: DispatchQueue, isCancelled: @escaping () -> Bool, next: @escaping () -> PlatformVideoEncoderFrame, completed: @escaping (String?) -> Void)
    func cancel()
}

public enum PlatformVideoWriterState { case inactive, writing, completed, failed }

public protocol PlatformVideoEncoderSink: AnyObject {
    var state: PlatformVideoWriterState { get }
    var ready: Bool { get }
    func start() -> Bool
    func observe(queue: DispatchQueue, changed: @escaping () -> Void)
    func append(_ image: PlatformImage, at time: PlatformVideoTime) -> Bool
    func finish(at time: PlatformVideoTime, queue: DispatchQueue, completed: @escaping (Bool) -> Void)
    func stop(cancelled: Bool)
}

public final class PlatformVideoEncoderRun: PlatformVideoEncoder {
    private enum Phase { case idle, writing, finishing, succeeded, failed }

    private let control = NSLock()
    private var callbackQueue: DispatchQueue?
    private var requested = false
    private let sink: PlatformVideoEncoderSink
    private let output: URL
    private let staging: URL
    private let directory: URL
    private var phase = Phase.idle
    private var last: PlatformVideoTime?
    private var completion: ((String?) -> Void)?

    public init?(output: URL, makeSink: (URL) throws -> PlatformVideoEncoderSink) {
        guard output.isFileURL, !FileManager.default.fileExists(atPath: output.path) else { return nil }
        let parent = output.deletingLastPathComponent()
        let directory = parent.appendingPathComponent(".video-encoder-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        let staging = directory.appendingPathComponent("video.mp4")
        do {
            self.sink = try makeSink(staging)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
        self.staging = staging
        self.directory = directory
        self.output = output
    }

    public func start(queue: DispatchQueue, isCancelled: @escaping () -> Bool, next: @escaping () -> PlatformVideoEncoderFrame, completed: @escaping (String?) -> Void) {
        let callbacks = DispatchQueue(label: "org.telegram.platform-video-encoder", target: queue)
        control.lock()
        guard callbackQueue == nil else { control.unlock(); return }
        callbackQueue = callbacks
        callbacks.async { [self] in
            begin(queue: callbacks, isCancelled: { [weak self] in self?.cancellationRequested != false || isCancelled() }, next: next, completed: completed)
        }
        control.unlock()
    }

    private var cancellationRequested: Bool {
        control.lock()
        defer { control.unlock() }
        return requested
    }

    private func begin(queue: DispatchQueue, isCancelled: @escaping () -> Bool, next: @escaping () -> PlatformVideoEncoderFrame, completed: @escaping (String?) -> Void) {
        completion = completed
        phase = .writing
        guard !isCancelled(), sink.start() else { return resolve(success: false) }
        sink.observe(queue: queue) { [weak self] in
            guard let self else { return }
            if self.sink.state == .failed { return self.resolve(success: false) }
            guard self.phase == .writing else { return }
            while self.sink.state == .writing && self.sink.ready {
                guard !isCancelled(), self.phase == .writing else { return self.resolve(success: false) }
                #if canImport(ObjectiveC)
                let frame = autoreleasepool { next() }
                #else
                let frame = next()
                #endif
                guard self.phase == .writing, !isCancelled() else { return self.resolve(success: false) }
                switch frame {
                case let .frame(image, time):
                    guard time.isValid, self.last.map({ $0.precedes(time) }) ?? true, self.sink.append(image, at: time) else { return self.resolve(success: false) }
                    self.last = time
                case let .finished(time):
                    guard time.isValid, let last = self.last, last.precedes(time) else { return self.resolve(success: false) }
                    self.phase = .finishing
                    self.sink.finish(at: time, queue: queue) { [weak self] success in
                        self?.resolve(success: success && !isCancelled())
                    }
                    return
                case .failed:
                    return self.resolve(success: false)
                }
            }
            if isCancelled() || self.sink.state == .failed { self.resolve(success: false) }
        }
    }

    private func resolve(success: Bool) {
        guard phase != .failed, phase != .succeeded else { return }
        phase = .failed
        sink.stop(cancelled: !success)
        let published = success && (try? FileManager.default.linkItem(at: staging, to: output)) != nil
        phase = published ? .succeeded : .failed
        try? FileManager.default.removeItem(at: directory)
        let complete = completion
        completion = nil
        complete?(published ? output.path : nil)
    }

    public func cancel() {
        control.lock()
        guard !requested else { control.unlock(); return }
        requested = true
        let callbacks = callbackQueue
        control.unlock()
        callbacks?.async { [self] in resolve(success: false) }
    }

    deinit {
        if phase != .succeeded && phase != .failed {
            sink.stop(cancelled: true)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

public protocol PlatformVideoAssetExport: AnyObject {
    var progress: Float { get }
    func start(completed: @escaping (Double?) -> Void)
    func cancel()
}

public protocol PlatformVideoEditComposition: AnyObject {
    func thumbnail(at time: PlatformVideoTime, maximumSize: CGSize) -> PlatformImage?
    func export(to url: URL, from start: PlatformVideoTime, to end: PlatformVideoTime, maximumBytes: Int64) -> PlatformVideoAssetExport?
}

public protocol PlatformVideoEditingSource: AnyObject {
    var duration: Double { get }
    var naturalSize: CGSize { get }
    var preferredTransform: AffineTransform { get }
    func composition(size: CGSize, transform: AffineTransform) -> PlatformVideoEditComposition?
    func preparePlayback(composition: PlatformVideoEditComposition)
    func seek(to time: PlatformVideoTime, end: PlatformVideoTime)
    func play(progress: @escaping (Double) -> Void, ended: @escaping () -> Void)
    func stop()
}
