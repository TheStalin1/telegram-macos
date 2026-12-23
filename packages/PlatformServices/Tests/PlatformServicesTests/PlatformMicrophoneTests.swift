import PlatformServices
import XCTest

final class PlatformMicrophoneTests: XCTestCase {
    func testTonePlaysOnRequestedQueueUntilLost() throws {
        let input = HeadlessMicrophone(), queue = DispatchQueue(label: "tone-test")
        let key = DispatchSpecificKey<Bool>()
        queue.setSpecific(key: key, value: true)
        let lost = expectation(description: "ordered loss")
        var events: [PlatformMicrophoneEvent] = []
        let token = try Platform.headless(microphone: input).microphone.open(deviceUID: "tone", on: queue) {
            XCTAssertEqual(DispatchQueue.getSpecific(key: key), true)
            events.append($0)
            if case .failed = $0 { lost.fulfill() }
        }
        defer { token.cancel() }
        input.playTone()
        input.disconnect()
        input.playTone()
        wait(for: [lost], timeout: 2)
        queue.sync {}
        XCTAssertThrowsError(try input.open(deviceUID: "tone", on: queue) { _ in XCTFail() }) { XCTAssertEqual($0 as? PlatformMicrophoneError, .deviceLost) }
        XCTAssertEqual(events.count, 2)
        guard case let .samples(frame) = events.first else { return XCTFail("missing tone") }
        XCTAssertEqual(frame.bytes.count, 960)
        XCTAssertEqual(frame.sampleRate, 48000)
        XCTAssertEqual(frame.level, 0.25, accuracy: 0.001)
        XCTAssertEqual(Array(events.dropFirst()), [.failed(.deviceLost)])
    }

    func testReplacementDeliversOnlyToTheNewStream() throws {
        let input = HeadlessMicrophone(), queue = DispatchQueue(label: "replacement")
        let changed = expectation(description: "old route ended"), sample = expectation(description: "new route active")
        var old: PlatformObservation?
        old = try input.open(deviceUID: nil, on: queue) { event in
            old?.cancel()
            XCTAssertEqual(event, .routeChanged)
            changed.fulfill()
        }
        defer { old?.cancel() }
        input.changeRoute()
        let new = try input.open(deviceUID: nil, on: queue) { event in
            guard case .samples = event else { return XCTFail() }
            sample.fulfill()
        }
        defer { new.cancel() }
        input.playTone()
        wait(for: [changed, sample], timeout: 2)
    }

    func testStopDropsQueuedSamplesAndIsIdempotent() throws {
        let input = HeadlessMicrophone(), queue = DispatchQueue(label: "stopped-tone")
        try queue.sync {
            let token = try input.open(deviceUID: nil, on: queue) { _ in XCTFail("after stop") }
            input.playTone()
            token.cancel()
            token.cancel()
        }
        input.playTone()
        queue.sync {}
    }

    func testCancellationDrainsAnInFlightSample() {
        let started = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        let cancelling = DispatchSemaphore(value: 0), stopped = DispatchSemaphore(value: 0)
        let delivery = PlatformMicrophoneDelivery(on: .global()) { event in
            guard case .samples = event else { return XCTFail() }
            started.signal()
            _ = resume.wait(timeout: .now() + 2)
        }
        delivery.send(.samples(.init(bytes: Data([0, 0]), sampleRate: 48000)))
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
        DispatchQueue.global().async {
            cancelling.signal()
            delivery.cancel()
            stopped.signal()
        }
        XCTAssertEqual(cancelling.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(stopped.wait(timeout: .now() + 0.05), .timedOut)
        resume.signal()
        XCTAssertEqual(stopped.wait(timeout: .now() + 2), .success)
        delivery.send(.failed(.deviceLost))
    }

    func testUnavailableDeniedAndUnknownDevicesDoNotOpen() {
        for (input, uid, failure): (PlatformMicrophone, String?, PlatformMicrophoneError) in [
            (Platform.headless().microphone, nil, .unavailable),
            (HeadlessMicrophone(permitted: false), nil, .permissionDenied),
            (HeadlessMicrophone(), "gone", .deviceLost)
        ] {
            XCTAssertThrowsError(try input.open(deviceUID: uid, on: .main) { _ in XCTFail() }) {
                XCTAssertEqual($0 as? PlatformMicrophoneError, failure)
            }
        }
        XCTAssertEqual(PlatformMicrophonePCM(bytes: Data([0, 128]), sampleRate: 48000).level, 1)
    }
}
