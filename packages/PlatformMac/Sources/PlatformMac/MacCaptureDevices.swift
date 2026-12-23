import AVFoundation
import CoreAudio
import PlatformMacSystem
import PlatformServices

extension AVCaptureDevice: @retroactive PlatformCaptureInput {
    public var capturesVideo: Bool { hasMediaType(.video) }
    public var capturesMuxedMedia: Bool { hasMediaType(.muxed) }
}

private extension Notification.Name {
    static let audioInputChanged = Notification.Name("PlatformMac.audioInputChanged")
    static let audioDevicesChanged = Notification.Name("PlatformMac.audioDevicesChanged")
    static let audioSampleRateChanged = Notification.Name("PlatformMac.audioSampleRateChanged")
}

private let audioInputListener: AudioObjectPropertyListenerProc = { _, _, _, _ in
    NotificationCenter.default.post(name: .audioInputChanged, object: nil)
    return 0
}

private let audioDevicesListener: AudioObjectPropertyListenerProc = { _, _, _, _ in
    NotificationCenter.default.post(name: .audioDevicesChanged, object: nil)
    return 0
}

private let audioSampleRateListener: AudioObjectPropertyListenerProc = { _, _, _, _ in
    NotificationCenter.default.post(name: .audioSampleRateChanged, object: nil)
    return 0
}

final class MacCaptureDevices: PlatformCaptureDevices {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    func cameras(includingMuxed: Bool) -> [PlatformCaptureInput] {
        (AVCaptureDevice.devices(for: .video) + (includingMuxed ? AVCaptureDevice.devices(for: .muxed) : [])).filter { $0.isConnected && !$0.isSuspended }
    }

    func cameraPreview(uniqueID: String, mirrored: Bool?, fills: Bool) -> PlatformCameraPreview? {
        AVCaptureDevice(uniqueID: uniqueID).map {
            MacCameraPreview(input: try? AVCaptureDeviceInput(device: $0), mirrored: mirrored ?? MacCameraPreview.isNaturallyMirrored($0), fills: fills)
        }
    }

    func afterCameraPreviewChanges(_ action: @escaping () -> Void) { MacCameraPreview.afterQueuedChanges(action) }

    var microphones: [PlatformCaptureInput] { AVCaptureDevice.devices(for: .audio) }
    var defaultCamera: PlatformCaptureInput? { AVCaptureDevice.default(for: .video) }

    var defaultMicrophone: PlatformCaptureInput? {
        let defaultID = MacAudioObject.defaultDevice(kAudioHardwarePropertyDefaultInputDevice).map(MacAudioObject.uniqueID)
        return microphones.first { $0.uniqueID == defaultID } ?? microphones.first
    }

    var audioOutputs: [PlatformAudioOutput] {
        MacAudioObject.allDevices().filter {
            MacAudioObject.isOutputDevice($0) && !MacAudioObject.isPrivateAggregateDevice($0)
        }.map {
            PlatformAudioOutput(id: $0, uniqueID: MacAudioObject.uniqueID($0), localizedName: MacAudioObject.name($0))
        }
    }

    var defaultAudioOutputID: String {
        MacAudioObject.uniqueID(MacAudioObject.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) ?? AudioDeviceID(kAudioObjectUnknown))
    }

    func observeChanges(on queue: DispatchQueue, _ handler: @escaping () -> Void) -> PlatformObservation {
        let notifications = NotificationCenter.default.observe([
            .AVCaptureDeviceWasConnected, .AVCaptureDeviceWasDisconnected, .audioDevicesChanged, .audioInputChanged,
        ], handler)
        let listeners = [(kAudioHardwarePropertyDefaultInputDevice, audioInputListener), (kAudioHardwarePropertyDevices, audioDevicesListener)]
        queue.async {
            for (selector, listener) in listeners {
                var address = MacAudioObject.address(selector)
                AudioObjectAddPropertyListener(Self.system, &address, listener, nil)
            }
        }
        return PlatformBlockObservation {
            notifications.cancel()
            for (selector, listener) in listeners {
                var address = MacAudioObject.address(selector)
                AudioObjectRemovePropertyListener(Self.system, &address, listener, nil)
            }
        }
    }

    func observeSampleRates(of outputs: [PlatformAudioOutput], _ handler: @escaping () -> Void) -> PlatformObservation {
        let notifications = NotificationCenter.default.observe([.audioSampleRateChanged], handler)
        for output in outputs {
            var address = MacAudioObject.address(kAudioDevicePropertyStreamFormat, scope: kAudioObjectPropertyScopeOutput)
            AudioObjectAddPropertyListener(output.id, &address, audioSampleRateListener, nil)
        }
        return PlatformBlockObservation {
            notifications.cancel()
            for output in outputs {
                var address = MacAudioObject.address(kAudioDevicePropertyStreamFormat, scope: kAudioObjectPropertyScopeOutput)
                AudioObjectRemovePropertyListener(output.id, &address, audioSampleRateListener, nil)
            }
        }
    }
}

enum MacAudioObject {
    static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ selector: AudioObjectPropertySelector, of device: AudioDeviceID) -> String {
        var size = UInt32(MemoryLayout<CFString>.size)
        var address = address(selector)
        var result: CFString = "" as CFString
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &result)
        return result as String
    }

    static func uniqueID(_ device: AudioDeviceID) -> String { string(kAudioDevicePropertyDeviceUID, of: device) }
    static func name(_ device: AudioDeviceID) -> String { string(kAudioDevicePropertyDeviceNameCFString, of: device) }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = address(selector)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    static func isOutputDevice(_ device: AudioDeviceID) -> Bool {
        var size: UInt32 = 256
        var address = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
        _ = AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size)
        return size > 0
    }

    static func isPrivateAggregateDevice(_ device: AudioDeviceID) -> Bool {
        var transportAddress = address(kAudioDevicePropertyTransportType)
        var transportType: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &transportAddress, 0, nil, &size, &transportType) == noErr, transportType == kAudioDeviceTransportTypeAggregate else {
            return false
        }
        var compositionAddress = address(kAudioAggregateDevicePropertyComposition)
        var composition: CFDictionary = [:] as CFDictionary
        size = UInt32(MemoryLayout<CFDictionary>.size)
        guard AudioObjectGetPropertyData(device, &compositionAddress, 0, nil, &size, &composition) == noErr, let dictionary = composition as? [String: Any] else {
            return false
        }
        return (dictionary[kAudioAggregateDeviceIsPrivateKey] as? NSNumber)?.boolValue ?? false
    }

    static func allDevices() -> [AudioDeviceID] {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        _ = AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        let count = size / UInt32(MemoryLayout<AudioDeviceID>.size)
        var devices = [AudioDeviceID](repeating: 0, count: Int(count))
        size = count * UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices)
        return devices
    }
}

final class MacMicrophone: PlatformMicrophone {
    private let permissions: PlatformCapturePermissions
    private let hardware = DispatchQueue(label: "org.telegram.microphone.hal")

    init(permissions: PlatformCapturePermissions) { self.permissions = permissions }

    func open(deviceUID: String?, on queue: DispatchQueue, receive: @escaping (PlatformMicrophoneEvent) -> Void) throws -> PlatformObservation {
        let session = Capture(deviceUID, hardware, PlatformMicrophoneDelivery(on: queue, receive: receive))
        switch permissions.status(of: .audio) {
        case .denied: throw PlatformMicrophoneError.permissionDenied
        case .granted: try hardware.sync { try session.start() }
        case .undetermined:
            permissions.request(.audio) { granted in
                self.hardware.async {
                    guard !session.closed else { return }
                    guard granted else { return session.finish(.failed(.permissionDenied)) }
                    do { try session.start() } catch { session.finish(.failed(error as? PlatformMicrophoneError ?? .unavailable)) }
                }
            }
        }
        return PlatformBlockObservation { session.cancel() }
    }

    private final class Capture {
        let uid: String?, hardware: DispatchQueue, delivery: PlatformMicrophoneDelivery
        private(set) var closed = false
        private var unit: AUAudioUnit?
        private var timer: DispatchSourceTimer?
        private var buffers: MacMicrophoneBuffers?
        private var sampleRate = 0
        private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

        init(_ uid: String?, _ hardware: DispatchQueue, _ delivery: PlatformMicrophoneDelivery) {
            (self.uid, self.hardware, self.delivery) = (uid, hardware, delivery)
        }

        private var device: AudioDeviceID? {
            if let uid { return MacAudioObject.allDevices().first { MacAudioObject.uniqueID($0) == uid } }
            return MacAudioObject.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        }

        private static func rate(_ id: AudioDeviceID) -> Double? {
            var address = MacAudioObject.address(kAudioDevicePropertyNominalSampleRate)
            var rate = 0.0, size = UInt32(MemoryLayout<Double>.size)
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr,
                  size == MemoryLayout<Double>.size, rate.isFinite, (1...768_000).contains(rate) else { return nil }
            var alive: UInt32 = 0
            address = MacAudioObject.address(kAudioDevicePropertyDeviceIsAlive)
            size = UInt32(MemoryLayout.size(ofValue: alive))
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &alive) == noErr, alive != 0 else { return nil }
            return rate
        }

        func start() throws {
            guard let id = device, let rate = Self.rate(id) else { throw PlatformMicrophoneError.deviceLost }
            do {
                let description = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                    componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
                let au = try AUAudioUnit(componentDescription: description)
                unit = au
                au.isOutputEnabled = false
                au.isInputEnabled = true
                try au.setDeviceID(id)
                guard au.canPerformInput else { throw PlatformMicrophoneError.unavailable }
                au.isInputEnabled = true
                guard au.isInputEnabled else { throw PlatformMicrophoneError.unavailable }
                guard au.outputBusses.count > 1, let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: false) else { throw PlatformMicrophoneError.unavailable }
                try au.outputBusses[1].setFormat(format)
                try au.allocateRenderResources()
                guard let buffers = MacMicrophoneBuffers(capacity: au.maximumFramesToRender) else { throw PlatformMicrophoneError.unavailable }
                self.buffers = buffers
                sampleRate = Int(rate.rounded())
                au.inputHandler = buffers.handler(render: au.renderBlock)
                let routeCheck: () -> Void = { [weak self] in self?.checkRoute(id: id, rate: rate) }
                let timer = DispatchSource.makeTimerSource(queue: hardware)
                timer.setEventHandler { [weak self] in
                    guard let self, !closed else { return }
                    drain()
                    if buffers.failed {
                        routeCheck()
                        if !closed { finish(.failed(.unavailable)) }
                    }
                }
                timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
                self.timer = timer
                timer.resume()
                let system = AudioObjectID(kAudioObjectSystemObject)
                try watch(system, kAudioHardwarePropertyDevices, routeCheck)
                if uid == nil { try watch(system, kAudioHardwarePropertyDefaultInputDevice, routeCheck) }
                try watch(id, kAudioDevicePropertyNominalSampleRate, routeCheck)
                try watch(id, kAudioDevicePropertyDeviceIsAlive, routeCheck)
                try au.startHardware()
                routeCheck()
            } catch {
                tearDown()
                throw error as? PlatformMicrophoneError ?? PlatformMicrophoneError.unavailable
            }
        }

        private func checkRoute(id: AudioDeviceID, rate: Double) {
            guard !closed else { return }
            guard let current = device, let currentRate = Self.rate(current) else { return finish(.failed(.deviceLost)) }
            if current != id || currentRate != rate { finish(.routeChanged) }
        }

        private func watch(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ changed: @escaping () -> Void) throws {
            var address = MacAudioObject.address(selector)
            let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
            guard AudioObjectAddPropertyListenerBlock(id, &address, hardware, block) == noErr else { throw PlatformMicrophoneError.unavailable }
            listeners.append((id, address, block))
        }

        private func drain() {
            guard let buffers else { return }
            for _ in 0..<32 {
                guard let bytes = buffers.takeSamples() else { break }
                delivery.send(.samples(.init(bytes: bytes, sampleRate: sampleRate)))
            }
        }

        private func tearDown(flush: Bool = false) {
            timer?.cancel()
            timer = nil
            for (id, var address, block) in listeners { AudioObjectRemovePropertyListenerBlock(id, &address, hardware, block) }
            listeners.removeAll()
            if let unit {
                unit.stopHardware()
                if flush { drain() }
                unit.inputHandler = nil
                if unit.renderResourcesAllocated { unit.deallocateRenderResources() }
            }
            unit = nil
            buffers = nil
        }

        func finish(_ event: PlatformMicrophoneEvent) {
            guard !closed else { return }
            closed = true
            tearDown(flush: true)
            delivery.send(event)
        }

        func cancel() {
            delivery.cancel()
            hardware.async { self.closed = true; self.tearDown() }
        }
    }
}
