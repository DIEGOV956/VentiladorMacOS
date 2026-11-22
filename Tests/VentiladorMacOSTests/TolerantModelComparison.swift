import Foundation
import XCTest

// Debug and Release builds may contract floating-point operations differently
// (for example with fused multiply-add), so the last bits of a trained model
// can differ between configurations without any behavioural change. Model
// snapshots are therefore compared numerically with a very tight tolerance
// instead of by raw JSON bytes.

func assertModelSnapshotEqual<T: Encodable>(
    _ actual: T,
    _ expected: T,
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let actualObject = try JSONSerialization.jsonObject(with: encoder.encode(actual))
    let expectedObject = try JSONSerialization.jsonObject(with: encoder.encode(expected))
    assertJSONEquivalent(actualObject, expectedObject, path: "$", file: file, line: line)
}

func assertWeightMatricesEqual(
    _ actual: [[Double]],
    _ expected: [[Double]],
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertEqual(actual.count, expected.count, "row count", file: file, line: line)
    for row in 0..<min(actual.count, expected.count) {
        XCTAssertEqual(
            actual[row].count, expected[row].count,
            "column count in row \(row)", file: file, line: line
        )
        for column in 0..<min(actual[row].count, expected[row].count) {
            assertApproximatelyEqual(
                actual[row][column], expected[row][column],
                path: "[\(row)][\(column)]", file: file, line: line
            )
        }
    }
}

private func assertJSONEquivalent(
    _ actual: Any,
    _ expected: Any,
    path: String,
    file: StaticString,
    line: UInt
) {
    switch (actual, expected) {
    case let (actualDictionary as [String: Any], expectedDictionary as [String: Any]):
        XCTAssertEqual(
            Set(actualDictionary.keys), Set(expectedDictionary.keys),
            "keys of \(path)", file: file, line: line
        )
        for key in actualDictionary.keys.sorted() where expectedDictionary[key] != nil {
            assertJSONEquivalent(
                actualDictionary[key]!, expectedDictionary[key]!,
                path: "\(path).\(key)", file: file, line: line
            )
        }
    case let (actualArray as [Any], expectedArray as [Any]):
        XCTAssertEqual(
            actualArray.count, expectedArray.count,
            "count of \(path)", file: file, line: line
        )
        for index in 0..<min(actualArray.count, expectedArray.count) {
            assertJSONEquivalent(
                actualArray[index], expectedArray[index],
                path: "\(path)[\(index)]", file: file, line: line
            )
        }
    case let (actualNumber as NSNumber, expectedNumber as NSNumber):
        let actualValue = actualNumber.doubleValue
        let expectedValue = expectedNumber.doubleValue
        if actualValue.isFinite && expectedValue.isFinite {
            assertApproximatelyEqual(actualValue, expectedValue, path: path, file: file, line: line)
        } else {
            XCTAssertEqual(
                actualValue, expectedValue,
                "\(path) is not finite", file: file, line: line
            )
        }
    case let (actualString as String, expectedString as String):
        XCTAssertEqual(actualString, expectedString, path, file: file, line: line)
    default:
        XCTAssertEqual(
            String(describing: actual), String(describing: expected),
            path, file: file, line: line
        )
    }
}

private func assertApproximatelyEqual(
    _ actual: Double,
    _ expected: Double,
    path: String,
    file: StaticString,
    line: UInt
) {
    let scale = max(1.0, abs(actual), abs(expected))
    XCTAssertEqual(
        actual, expected, accuracy: 1e-9 * scale,
        "\(path) differed beyond the Debug/Release floating-point tolerance",
        file: file, line: line
    )
}
