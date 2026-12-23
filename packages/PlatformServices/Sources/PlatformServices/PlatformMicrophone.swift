import Foundation

public struct PlatformMicrophonePCM: Equatable {
    public let bytes: Data
    public let sampleRate: Int

    public init(bytes: Data, sampleRate: Int) {
        self.bytes = bytes
        self.sampleRate = sampleRate
    }

    public var level: Float {
        var peak = 0, iterator = bytes.makeIterator()
        while let low = iterator.next(), let high = iterator.next() {
            peak = max(peak, abs(Int(Int16(bitPattern: UInt16(low) | UInt16(high) << 8))))
        }
        return Float(peak) / 32768
    }
}

public enum PlatformMicrophoneError: Error, Equatable {
    case permissionDenied, deviceLost, unavailable
}

public enum PlatformMicrophoneEvent: Equatable {
    case samples(PlatformMicrophonePCM), routeChanged, failed(PlatformMicrophoneError)

    fileprivate var endsStream: Bool {
        if case .samples = self { return false }
        return true
    }
}

public protocol PlatformMicrophone: AnyObject {
    func open(deviceUID: String?, on queue: DispatchQueue, receive: @escaping (PlatformMicrophoneEvent) -> Void) throws -> PlatformObservation
}

final class UnavailableMicrophone: PlatformMicrophone {
    func open(deviceUID: String?, on queue: DispatchQueue, receive: @escaping (PlatformMicrophoneEvent) -> Void) throws -> PlatformObservation {
        throw PlatformMicrophoneError.unavailable
    }
}

public final class PlatformMicrophoneDelivery: PlatformObservation {
    private let queue: DispatchQueue, lock = NSRecursiveLock()
    private var receive: ((PlatformMicrophoneEvent) -> Void)?

    public init(on target: DispatchQueue, receive: @escaping (PlatformMicrophoneEvent) -> Void) {
        queue = DispatchQueue(label: "PlatformMicrophone.delivery", target: target)
        self.receive = receive
    }

    public func send(_ event: PlatformMicrophoneEvent) {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard let receive = self.receive else { return }
            if event.endsStream { self.receive = nil }
            receive(event)
        }
    }

    public func cancel() { lock.withLock { receive = nil } }
}

public final class HeadlessMicrophone: PlatformMicrophone {
    private let permitted: Bool, lock = NSLock()
    private var streams: [UUID: PlatformMicrophoneDelivery] = [:]
    private var connected = true
    public init(permitted: Bool = true) { self.permitted = permitted }

    public func open(deviceUID: String?, on queue: DispatchQueue, receive: @escaping (PlatformMicrophoneEvent) -> Void) throws -> PlatformObservation {
        guard permitted else { throw PlatformMicrophoneError.permissionDenied }
        let id = UUID(), delivery = PlatformMicrophoneDelivery(on: queue, receive: receive)
        try lock.withLock {
            guard connected, deviceUID == nil || deviceUID == "tone" else { throw PlatformMicrophoneError.deviceLost }
            streams[id] = delivery
        }
        return PlatformBlockObservation { [weak self] in
            delivery.cancel()
            self?.lock.withLock { self?.streams[id] = nil }
        }
    }

    public func playTone() {
        var bytes = Data()
        for frame in 0..<480 {
            let sample = UInt16(bitPattern: Int16(8192 * sin(Double(frame) * 2 * .pi / 48)))
            bytes.append(UInt8(truncatingIfNeeded: sample))
            bytes.append(UInt8(sample >> 8))
        }
        publish(.samples(.init(bytes: bytes, sampleRate: 48000)))
    }

    public func changeRoute() { publish(.routeChanged) }
    public func disconnect() { publish(.failed(.deviceLost)) }

    private func publish(_ event: PlatformMicrophoneEvent) {
        lock.withLock {
            if case .failed = event { connected = false }
            for delivery in streams.values { delivery.send(event) }
            if event.endsStream { streams.removeAll() }
        }
    }
}
