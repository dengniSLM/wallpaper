import XCTest
@testable import AuraWallCore

final class AuraWallSmokeTests: XCTestCase {
    func testAspectClassification() {
        XCTAssertEqual(AspectCategory.classify(width: 3840, height: 2160), .standardLandscape)
        XCTAssertEqual(AspectCategory.classify(width: 3440, height: 1440), .ultrawide)
        XCTAssertEqual(AspectCategory.classify(width: 1440, height: 2560), .portrait)
    }
}
