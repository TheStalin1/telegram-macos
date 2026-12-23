import Foundation
import PlatformServices
import SwiftSignalKit
import TelegramCallsCore

private let queue = Queue(name: "micro-listen", qos: .background)

private final class MicroListenerContextObject {
    private let devicesDisposable = MetaDisposable()
    private let devices: DevicesContext
    private let deviceUID: String
    private let queue: Queue
    private var capture: PlatformObservation?
    private var session: UUID?
    private var onSpeaking: ((Float) -> Void)?
    private var always = false
    private var paused = true
    private var micLevelPeak: Int16 = 0
    private var micLevelPeakCount = 0
    private var stack: [Float] = [] {
        didSet {
            if stack.count >= 70, let last = stack.last, onSpeaking != nil {
                onSpeaking?(last)
                onSpeaking = nil
                pause()
            }
        }
    }

    init(queue: Queue, devices: DevicesContext, deviceUID: String) {
        (self.devices, self.queue, self.deviceUID) = (devices, queue, deviceUID)
    }

    deinit {
        endCapture()
        devicesDisposable.dispose()
    }

    func pause() { if !paused { stop() } }

    func resume(onSpeaking: @escaping (Float) -> Void, always: Bool) {
        guard paused else { return }
        (paused, self.always, self.onSpeaking) = (false, always, onSpeaking)
        devicesDisposable.set(combineLatest(queue: queue, devices.signal, requestMicrophonePermission()).start(next: { [weak self] _, permission in
            guard let self, !paused else { return }
            if permission { start() } else { endCapture() }
        }))
    }

    private func start() {
        guard capture == nil else { return }
        let id = UUID()
        session = id
        capture = try? Platform.current.microphone.open(deviceUID: deviceUID, on: queue.queue) { [weak self] event in
            guard let self, session == id, !paused else { return }
            switch event {
            case let .samples(frame): consume(frame)
            case .routeChanged:
                endCapture()
                start()
            case .failed:
                endCapture()
            }
        }
    }

    func stop() {
        assert(queue.isCurrent())
        paused = true
        devicesDisposable.set(nil)
        endCapture()
    }

    private func endCapture() {
        let wasListening = capture != nil
        session = nil
        capture?.cancel()
        capture = nil
        (micLevelPeak, micLevelPeakCount) = (0, 0)
        if wasListening && !paused && always { onSpeaking?(0) }
    }

    private func consume(_ frame: PlatformMicrophonePCM) {
        assert(queue.isCurrent())
        let bytes = Array(frame.bytes), sampleRate = frame.sampleRate
        let count = bytes.count / 2
        func sampleAt(_ i: Int) -> Int16 { Int16(bitPattern: UInt16(bytes[i &* 2]) | UInt16(bytes[i &* 2 &+ 1]) &<< 8) }
        var (peak, seen) = (micLevelPeak, micLevelPeakCount)
        func feed(_ raw: Int16) {
            peak = max(peak, raw == .min ? .max : abs(raw))
            seen += 1
            guard seen >= 1200 else { return }
            let level = Float(peak) / 4000.0
            if always { onSpeaking?(level) } else if level >= 0.4 { stack.append(level) }
            (peak, seen) = (0, 0)
        }
        if sampleRate == 16000 {
            for i in 0 ..< count {
                let (curr, next) = (sampleAt(i), i + 1 < count ? sampleAt(i + 1) : sampleAt(i))
                feed(curr)
                feed(curr / 3 + next / 3 * 2)
                feed(curr / 3 * 2 + next / 3)
            }
        } else {
            for i in 0 ..< count { feed(sampleAt(i)) }
        }
        (micLevelPeak, micLevelPeakCount) = (peak, seen)
    }
}

public final class MicroListenerContext {
    private let contextRef: QueueLocalObject<MicroListenerContextObject>

    public init(devices: DevicesContext, deviceUID: String) {
        contextRef = .init(queue: queue) { MicroListenerContextObject(queue: queue, devices: devices, deviceUID: deviceUID) }
    }

    deinit { contextRef.syncWith { $0.stop() } }
    public func pause() { contextRef.syncWith { $0.pause() } }

    public func resume(onSpeaking: @escaping (Float) -> Void, always: Bool = false) {
        contextRef.syncWith { $0.resume(onSpeaking: { value in DispatchQueue.main.async { onSpeaking(value) } }, always: always) }
    }
}

