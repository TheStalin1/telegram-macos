import Foundation
import SwiftSignalKit
@testable import MediaRecorder
import OnDeviceSpeech
import PlatformServices
import XCTest

final class AudioRecorderPausedBufferTests: XCTestCase {
    func testBufferArrivingWhilePausedIsDroppedAndDoesNotReportRecording() {
        XCTAssertTrue(Thread.isMainThread)
        let micLevel = ValuePromise<Float>(0.0)
        let recordingState = ValuePromise<AudioRecordingState>(.paused(duration: 0.0), ignoreRepeated: false)
        var states: [AudioRecordingState] = []
        let disposable = recordingState.get().start(next: { states.append($0) })
        defer { disposable.dispose() }
        let path = NSTemporaryDirectory() + "paused-buffer-\(UUID().uuidString).ogg"
        defer { try? FileManager.default.removeItem(atPath: path) }

        let context = ManagedAudioRecorderContext(queue: Queue.mainQueue(), micLevel: micLevel, recordingState: recordingState, liveUploading: nil, dataItem: DataItem(path: path))
        context.processCapturedPCM(.init(bytes: Data(repeating: 1, count: 1920), sampleRate: 48000))

        XCTAssertFalse(states.contains { state in
            if case .recording = state {
                return true
            }
            return false
        })
    }
}
