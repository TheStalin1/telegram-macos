import AudioToolbox
import PlatformMacSystem
import XCTest

final class MacMicrophoneBuffersTests: XCTestCase {
    func testPCMIsCopiedInRenderOrderAndCanWrap() throws {
        let buffers = try XCTUnwrap(MacMicrophoneBuffers(capacity: 16))
        let input = buffers.handler { _, _, _, _, _, _ in noErr }
        var flags = AudioUnitRenderActionFlags(), timestamp = AudioTimeStamp()
        for _ in 0..<50 {
            for frames in [1, 4, 16] { input(&flags, &timestamp, UInt32(frames), 1) }
            for frames in [1, 4, 16] { XCTAssertEqual(buffers.takeSamples(), Data(count: frames * 2)) }
            XCTAssertNil(buffers.takeSamples())
        }
        XCTAssertFalse(buffers.failed)
    }

    func testBoundsFullQueueAndFailedRendersNeverExposePartialPCM() throws {
        XCTAssertNil(MacMicrophoneBuffers(capacity: 0))
        XCTAssertNil(MacMicrophoneBuffers(capacity: 65537))
        var flags = AudioUnitRenderActionFlags(), timestamp = AudioTimeStamp()
        for (capacity, count, status): (UInt32, Int, OSStatus) in [(1, 33, noErr), (1, 1, -1)] {
            let buffers = try XCTUnwrap(MacMicrophoneBuffers(capacity: capacity))
            let input = buffers.handler { _, _, _, _, _, _ in status }
            for _ in 0..<count { input(&flags, &timestamp, 1, 1) }
            XCTAssertTrue(buffers.failed)
            var drained = 0
            while buffers.takeSamples() != nil { drained += 1 }
            XCTAssertEqual(drained, status == noErr ? 32 : 0)
        }
        let buffers = try XCTUnwrap(MacMicrophoneBuffers(capacity: 1))
        let input = buffers.handler { _, _, _, _, _, _ in XCTFail("oversize frame reached render"); return noErr }
        input(&flags, &timestamp, 2, 1)
        XCTAssertTrue(buffers.failed)
        XCTAssertNil(buffers.takeSamples())
    }
}
