import XCTest
@testable import AvatarEditorUI

final class EditedAvatarVideoRangeTests: XCTestCase {
    func testTrimPreservesQuantizedTimelineAndRelativeCover() throws {
        let range = try XCTUnwrap(EditedAvatarVideoRange(duration: 3, leftTrim: 0.25, rightTrim: 0.75, keyFrame: 1))
        XCTAssertEqual(range.start.ticks, 750)
        XCTAssertEqual(range.end.ticks, 2250)
        XCTAssertEqual(range.thumbnailTime.ticks, 2200)
        XCTAssertEqual(try XCTUnwrap(range.keyFrame), 1.45, accuracy: 1e-9)
    }

    func testInvalidAndSubTickRangesAreRefused() {
        XCTAssertNil(EditedAvatarVideoRange(duration: .infinity, leftTrim: 0, rightTrim: 1, keyFrame: nil))
        XCTAssertNil(EditedAvatarVideoRange(duration: 0.0001, leftTrim: 0, rightTrim: 1, keyFrame: nil))
        XCTAssertNil(EditedAvatarVideoRange(duration: 4, leftTrim: 0.4, rightTrim: 0.4, keyFrame: nil))
        XCTAssertNil(EditedAvatarVideoRange(duration: 4, leftTrim: 0, rightTrim: 1, keyFrame: .nan))
    }

    func testVeryShortValidRangeUsesItsStartAsCover() throws {
        let range = try XCTUnwrap(EditedAvatarVideoRange(duration: 0.008, leftTrim: 0.25, rightTrim: 0.75, keyFrame: nil))
        XCTAssertEqual(range.thumbnailTime, range.start)
        XCTAssertNil(range.keyFrame)
    }
}
