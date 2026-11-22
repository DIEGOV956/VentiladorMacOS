import XCTest
@testable import VentiladorMacOS

final class NumericBoundaryTests: XCTestCase {
    func testSafeIntegerConversionHandlesRoundedIntegerBoundaries() {
        XCTAssertEqual(Double(Int.max).safeInt, Int.max)
        XCTAssertEqual(Double(Int.max).nextUp.safeInt, Int.max)
        XCTAssertEqual(Double(Int.max).nextDown.safeInt, Int(Double(Int.max).nextDown))
        XCTAssertEqual(Double(Int.min).safeInt, Int.min)
        XCTAssertEqual(Double(Int.min).nextDown.safeInt, Int.min)
        XCTAssertEqual(Double.greatestFiniteMagnitude.safeInt, Int.max)
        XCTAssertEqual((-Double.greatestFiniteMagnitude).safeInt, Int.min)
        XCTAssertEqual(Double.nan.safeInt, 0)
        XCTAssertEqual(Double.infinity.safeInt, 0)
        XCTAssertEqual((-Double.infinity).safeInt, 0)
        XCTAssertEqual(42.9.safeInt, 42)
    }
}
