import PlatformServices
import XCTest
@testable import AvatarEditorUI

final class AvatarVideoPlatformTests: XCTestCase {
    func testMissingEncoderIsReportedBeforeExport() {
        XCTAssertThrowsError(try AvatarVideoExport(codec: PlatformVideoEncoderConfiguration.h264, platform: Platform.headless()))
    }
}
