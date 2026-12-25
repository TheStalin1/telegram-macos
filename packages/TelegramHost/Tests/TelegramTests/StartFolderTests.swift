import Foundation
@testable import TelegramStart
import XCTest

final class StartFolderTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory

    func testAnUnavailableDefaultHomeReportsTheMissingFolder() {
        let home = StartFolder.defaultHome(in: [], name: nil)
        XCTAssertNil(home)
        XCTAssertThrowsError(try StartFolder.requireHome(home)) {
            XCTAssertEqual(String(describing: $0), "No application support directory; specify --root <folder>.")
        }
        XCTAssertFalse(StartFolder.isHome(directory, home: home))
    }

    func testTheFirstSupportDirectoryKeepsTheDefaultOrBundleName() throws {
        let first = directory.appendingPathComponent("first"), other = directory.appendingPathComponent("other")
        let standard = try StartFolder.requireHome(StartFolder.defaultHome(in: [first, other], name: nil))
        XCTAssertEqual(standard, first.appendingPathComponent("Telegram Desktop Loom"))
        XCTAssertTrue(StartFolder.isHome(standard, home: standard))
        XCTAssertFalse(StartFolder.isHome(other, home: standard))
        XCTAssertEqual(StartFolder.defaultHome(in: [first, other], name: "Telegram Test"), first.appendingPathComponent("Telegram Test"))
    }
}
