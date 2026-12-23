import Foundation
import XCTest
@testable import PlatformServices

final class PlatformVideoEncoderTests: XCTestCase {
    private final class HeadlessSink: PlatformVideoEncoderSink {
        let output: URL
        var state: PlatformVideoWriterState = .writing
        var ready = true
        var frames: [(PlatformImage, PlatformVideoTime)] = []
        var duration: PlatformVideoTime?
        let delivery = DispatchQueue(label: "encoder-tests")
        private let observed = DispatchGroup()
        private var queue: DispatchQueue!
        private var changed: (() -> Void)?
        func active() {
            guard observed.wait(timeout: .now() + 5) == .success else { return XCTFail("writer did not start") }
            queue.sync { changed?() }
        }
        func complete(_ success: Bool) { queue.sync { finished?(success) } }
        func failure() { queue.sync { state = .failed; changed?() } }
        var finished: ((Bool) -> Void)?
        var began = false
        var stopped: [Bool] = []
        var reject = false

        init(_ output: URL) { self.output = output; observed.enter() }

        func start() -> Bool {
            began = true
            return FileManager.default.createFile(atPath: output.path, contents: Data([0, 1]))
        }

        func observe(queue: DispatchQueue, changed: @escaping () -> Void) {
            self.queue = queue
            self.changed = changed
            observed.leave()
        }

        func append(_ image: PlatformImage, at time: PlatformVideoTime) -> Bool {
            guard !reject else { return false }
            frames.append((image, time))
            return true
        }

        func finish(at time: PlatformVideoTime, queue: DispatchQueue, completed: @escaping (Bool) -> Void) {
            duration = time
            finished = completed
        }

        func stop(cancelled: Bool) { stopped.append(cancelled) }
    }

    private func temporary() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("video-encoder-test-\(UUID().uuidString).mp4")
    }

    private func makeRun(_ output: URL) throws -> (PlatformVideoEncoderRun, HeadlessSink) {
        var sink: HeadlessSink?
        let run = try XCTUnwrap(PlatformVideoEncoderRun(output: output) { url in
            let result = HeadlessSink(url)
            sink = result
            return result
        })
        return (run, try XCTUnwrap(sink))
    }

    func testHeadlessClipPreservesFramesAndExactTimeWhileBackpressured() throws {
        let output = temporary()
        defer { try? FileManager.default.removeItem(at: output) }
        let (run, sink) = try makeRun(output)
        let first = try XCTUnwrap(PlatformImage(width: 1, height: 1, pixels: PlatformPixels(premultipliedRGBA: Data([255, 0, 0, 255]))))
        let second = try XCTUnwrap(PlatformImage(width: 1, height: 1, pixels: PlatformPixels(premultipliedRGBA: Data([0, 0, 255, 255]))))
        let firstTime = PlatformVideoTime(ticks: 0, timescale: 30)
        let secondTime = PlatformVideoTime(ticks: 1, timescale: 30)
        let duration = PlatformVideoTime(ticks: 3, timescale: 60)
        var index = 0
        var paths: [String?] = []
        run.start(queue: sink.delivery, isCancelled: { false }, next: {
            defer { index += 1 }
            switch index {
            case 0:
                sink.ready = false
                return .frame(first, firstTime)
            case 1: return .frame(second, secondTime)
            default: return .finished(duration)
            }
        }, completed: { paths.append($0) })
        sink.active()
        XCTAssertEqual(index, 1)
        XCTAssertEqual(sink.frames.map(\.1), [firstTime])
        XCTAssertNil(sink.duration)
        sink.ready = true
        sink.active()
        XCTAssertEqual(sink.frames.map(\.1), [firstTime, secondTime])
        XCTAssertEqual(sink.frames.map(\.0), [first, second])
        XCTAssertEqual(sink.duration, duration)
        XCTAssertTrue(paths.isEmpty)
        sink.state = .completed
        sink.active()
        XCTAssertEqual(index, 3)
        XCTAssertTrue(paths.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sink.output.path))
        sink.complete(true)
        sink.complete(false)
        sink.failure()
        run.cancel()
        XCTAssertEqual(paths, [output.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(sink.stopped, [false])
    }

    func testCancellationDuringFinishRejectsLateSuccessAndDeletesFile() throws {
        let output = temporary()
        let (run, sink) = try makeRun(output)
        let image = try XCTUnwrap(PlatformImage(width: 1, height: 1, pixels: PlatformPixels(premultipliedRGBA: Data([1, 2, 3, 255]))))
        var frames = [PlatformVideoEncoderFrame.frame(image, .init(ticks: 0, timescale: 30)), .finished(.init(ticks: 1, timescale: 30))]
        var paths: [String?] = []
        run.start(queue: sink.delivery, isCancelled: { false }, next: { frames.removeFirst() }, completed: { paths.append($0) })
        sink.active()
        XCTAssertTrue(FileManager.default.fileExists(atPath: sink.output.path))
        run.cancel()
        sink.complete(true)
        XCTAssertEqual(paths, [nil])
        XCTAssertFalse(FileManager.default.fileExists(atPath: sink.output.deletingLastPathComponent().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testCancellationDuringRenderingDoesNotAppendFrame() throws {
        let output = temporary()
        let (run, sink) = try makeRun(output)
        var cancelled = false
        var paths: [String?] = []
        let image = try XCTUnwrap(PlatformImage(width: 1, height: 1, pixels: PlatformPixels(premultipliedRGBA: Data([1, 2, 3, 255]))))
        run.start(queue: sink.delivery, isCancelled: { cancelled }, next: {
            cancelled = true
            return .frame(image, .init(ticks: 0, timescale: 30))
        }, completed: { paths.append($0) })
        sink.active()
        XCTAssertTrue(sink.frames.isEmpty)
        XCTAssertEqual(paths, [nil])
        XCTAssertFalse(FileManager.default.fileExists(atPath: sink.output.deletingLastPathComponent().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testFailureRejectsFileAndOnlyCompletesOnce() throws {
        for end in [PlatformVideoEncoderFrame.failed, .finished(.init(ticks: 0, timescale: 60)), .finished(.init(ticks: -1, timescale: 30)), .finished(.init(ticks: 1, timescale: 0))] {
            let output = temporary()
            let (run, sink) = try makeRun(output)
            let image = try XCTUnwrap(PlatformImage(width: 1, height: 1, pixels: PlatformPixels(premultipliedRGBA: Data([1, 2, 3, 255]))))
            var frames = [PlatformVideoEncoderFrame.frame(image, .init(ticks: 0, timescale: 30)), end]
            var paths: [String?] = []
            run.start(queue: sink.delivery, isCancelled: { false }, next: { frames.removeFirst() }, completed: { paths.append($0) })
            sink.active()
            sink.failure()
            XCTAssertEqual(paths, [nil])
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
    }

    func testCrossQueueCancellationDuringFrameProductionDoesNotAppendOrPublish() throws {
        let output = temporary()
        let (run, sink) = try makeRun(output)
        let image = try XCTUnwrap(PlatformImage(width: 1, height: 1, pixels: .init(premultipliedRGBA: Data([1, 2, 3, 255]))))
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let done = expectation(description: "Cancelled exactly once")
        run.start(queue: sink.delivery, isCancelled: { false }, next: {
            entered.signal()
            guard resume.wait(timeout: .now() + 5) == .success else { return .failed }
            return .frame(image, .init(ticks: 0, timescale: 30))
        }, completed: {
            XCTAssertNil($0)
            done.fulfill()
        })
        DispatchQueue.global().async { sink.active() }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        run.cancel()
        resume.signal()
        wait(for: [done], timeout: 5)
        XCTAssertTrue(sink.frames.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sink.output.deletingLastPathComponent().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testDroppingAnActiveBackpressuredRunRemovesItsOwnPartialFile() throws {
        let output = temporary()
        var pair: (PlatformVideoEncoderRun, HeadlessSink)? = try makeRun(output)
        let sink = try XCTUnwrap(pair?.1)
        sink.ready = false
        weak var released = pair?.0
        pair?.0.start(queue: sink.delivery, isCancelled: { false }, next: { XCTFail("backpressured"); return .failed }, completed: { _ in })
        sink.active()
        XCTAssertTrue(FileManager.default.fileExists(atPath: sink.output.path))
        pair = nil
        XCTAssertNil(released)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sink.output.deletingLastPathComponent().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testPreexistingOutputIsNeverGivenToTheWriter() throws {
        let output = temporary()
        let original = Data([12, 34, 56])
        defer { try? FileManager.default.removeItem(at: output) }
        try original.write(to: output)
        XCTAssertNil(PlatformVideoEncoderRun(output: output) { _ in
            XCTFail("unexpected writer construction")
            return HeadlessSink(output)
        })
        XCTAssertEqual(try Data(contentsOf: output), original)
    }

    func testNewDestinationSurvivesCancelDeinitAndFailedFinish() throws {
        let original = Data([72, 81])
        for action in 0..<4 {
            let output = temporary()
            defer { try? FileManager.default.removeItem(at: output) }
            var staging: URL?
            do {
                let (run, sink) = try makeRun(output)
                staging = sink.output.deletingLastPathComponent()
                try original.write(to: output)
                switch action {
                case 0: run.cancel()
                case 1: break
                default:
                    let image = try XCTUnwrap(PlatformImage(width: 1, height: 1, pixels: PlatformPixels(premultipliedRGBA: Data([1, 2, 3, 255]))))
                    var frames: [PlatformVideoEncoderFrame] = [.frame(image, .init(ticks: 0, timescale: 30)), .finished(.init(ticks: 1, timescale: 30))]
                    var paths: [String?] = []
                    run.start(queue: sink.delivery, isCancelled: { false }, next: { frames.removeFirst() }, completed: { paths.append($0) })
                    sink.active()
                    sink.complete(action == 3)
                    XCTAssertEqual(paths, [nil])
                }
            }
            XCTAssertEqual(try Data(contentsOf: output), original)
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(staging).path))
        }
    }

    func testTimeConversionAndComparisonAreBounded() {
        XCTAssertNil(PlatformVideoTime(seconds: .infinity, timescale: 1000))
        XCTAssertNil(PlatformVideoTime(seconds: .nan, timescale: 1000))
        XCTAssertNil(PlatformVideoTime(seconds: 1, timescale: 0))
        XCTAssertNil(PlatformVideoTime(seconds: 9.3e18, timescale: 1000))
        XCTAssertEqual(PlatformVideoTime(seconds: 0.0005, timescale: 1000)?.ticks, 1)
        XCTAssertFalse(PlatformVideoTime(ticks: 1, timescale: 30).precedes(.init(ticks: 2, timescale: 60)))
        XCTAssertTrue(PlatformVideoTime(ticks: Int64.max - 1, timescale: Int32.max).precedes(.init(ticks: Int64.max, timescale: Int32.max)))
    }
}
