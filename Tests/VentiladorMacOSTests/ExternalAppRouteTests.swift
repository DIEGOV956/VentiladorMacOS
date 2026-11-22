import XCTest
import VentiladorAutomationCore
@testable import VentiladorMacOS

final class ExternalAppRouteTests: XCTestCase {
    func testOnlyExactNavigationRoutesAreAccepted() throws {
        for (name, expected) in [
            ("dashboard", ExternalAppRoute.dashboard), ("learning", .learning), ("report", .report),
        ] {
            XCTAssertEqual(ExternalAppRoute.parse(try XCTUnwrap(URL(string: "ventilador://\(name)"))), expected)
            for suffix in ["/extra", "?action=maximum", "#fragment", ":99", "?profileID=x"] {
                XCTAssertNil(ExternalAppRoute.parse(try XCTUnwrap(URL(string: "ventilador://\(name)\(suffix)"))))
            }
        }
        for value in ["https://dashboard", "ventilador://user@dashboard", "ventilador://unknown"] {
            XCTAssertNil(ExternalAppRoute.parse(try XCTUnwrap(URL(string: value))))
        }
    }

    func testAutomationRoutesRemainReviewRequestsAndExpire() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let command = AutomationCommand(action: .maximum, now: now)
        XCTAssertEqual(ExternalAppRoute.parse(command.url, now: now), .review(command))
        XCTAssertNil(ExternalAppRoute.parse(command.url, now: now.addingTimeInterval(61)))
        XCTAssertNil(ExternalAppRoute.parse(command.url, now: now.addingTimeInterval(-1)))
    }

    func testIndexedProfileLinksOnlySelectAnExistingIdentifierForReview() throws {
        let identifier = UUID()
        let link = try XCTUnwrap(URL(string: "ventilador://profile?profileID=\(identifier.uuidString)"))
        XCTAssertEqual(ExternalAppRoute.parse(link), .profile(identifier))
        for suffix in ["&action=maximum", "&profileID=\(identifier.uuidString)", "#x"] {
            XCTAssertNil(ExternalAppRoute.parse(try XCTUnwrap(URL(string: link.absoluteString + suffix))))
        }
        XCTAssertNil(ExternalAppRoute.parse(try XCTUnwrap(URL(string: "ventilador://profile?profileID=invalid"))))
    }
}
