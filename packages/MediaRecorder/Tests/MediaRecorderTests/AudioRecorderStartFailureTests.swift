import PlatformServices
import SwiftSignalKit
@testable import MediaRecorder
import OnDeviceSpeech
import XCTest

final class AudioRecorderStartFailureTests: XCTestCase {
    func testFailedSetupReportsPausedInsteadOfRecording() {
        XCTAssertTrue(Thread.isMainThread)
        let recordingState = ValuePromise<AudioRecordingState>(.paused(duration: 0.0), ignoreRepeated: false)
        var states: [AudioRecordingState] = []
        let disposable = recordingState.get().start(next: { states.append($0) })
        defer { disposable.dispose() }
        let path = NSTemporaryDirectory() + "start-failure-\(UUID().uuidString).ogg"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let context = ManagedAudioRecorderContext(queue: Queue.mainQueue(), micLevel: ValuePromise<Float>(0.0), recordingState: recordingState, liveUploading: nil, dataItem: DataItem(path: path))
        context.start(microphone: HeadlessMicrophone(permitted: false))
        XCTAssertFalse(states.contains { if case .recording = $0 { return true }; return false })
        XCTAssertEqual(states.last, .paused(duration: 0))
    }

    func testHeadlessCaptureFeedsDictationAndPausesOnDeviceLoss() {
        XCTAssertTrue(Thread.isMainThread)
        let input = HeadlessMicrophone(), id = UUID()
        let state = ValuePromise<AudioRecordingState>(.paused(duration: 0), ignoreRepeated: false)
        let path = NSTemporaryDirectory() + "capture-tone-\(UUID().uuidString).ogg"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let context = ManagedAudioRecorderContext(queue: Queue.mainQueue(), micLevel: ValuePromise<Float>(0), recordingState: state, liveUploading: nil, dataItem: DataItem(path: path))
        var recording = false
        let paused = expectation(description: "loss pauses an active recorder")
        let observation = state.get().start(next: { value in
            if case .recording = value { recording = true }
            if case .paused = value, recording { paused.fulfill() }
        })
        defer { observation.dispose() }
        var tapped = Data()
        _ = context.beginPCMTap(id: id) { tapped.append($0) }
        context.start(microphone: input)
        XCTAssertFalse(recording, "An open can still be awaiting permission")
        input.playTone()
        input.playTone()
        input.disconnect()
        input.playTone()
        wait(for: [paused], timeout: 2)
        XCTAssertEqual(tapped.count, 1920)
        XCTAssertTrue(tapped.contains { $0 != 0 })
        XCTAssertTrue(context.endPCMTap(id: id).isEmpty)
    }
}
