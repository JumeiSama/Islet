import XCTest
import IsletShared

final class VersionTests:XCTestCase {
    func testNumeric() {
        XCTAssertLessThan(ReleaseNumber("1.9")!,ReleaseNumber("1.10")!)
        XCTAssertEqual(ReleaseNumber("1.2"),ReleaseNumber("1.2.0"))
        XCTAssertGreaterThan(ReleaseNumber("0.0.1")!,ReleaseNumber("0")!)
    }
    func testInput() {
        for item in ["-1","1.",".1","1..0","1.2beta","1.0\n","１.０","1.2.3.4.5.6.7","1234567890"] {
            XCTAssertNil(ReleaseNumber(item))
        }
    }
}
