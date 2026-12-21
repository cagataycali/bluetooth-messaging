import BluetoothMessaging
@testable import Mesh
import XCTest

final class PlaceTests: XCTestCase {
    func testPeopleInTheSameDirectionStayReadable() {
        for n in [1, 2, 8, 20] {
            for start in [CGPoint(x: 60, y: -80), CGPoint(x: 100, y: -105), .zero] {
                let before = (0..<n).map { CGPoint(x: start.x + Double($0 % 3), y: start.y) }, after = spread(before, apart: 32, within: 147)
                XCTAssertEqual(after[0], before[0], "the person we look for keeps the true place")
                for i in after.indices { XCTAssertLessThan(hypot(after[i].x, after[i].y), 149); for j in 0..<i { XCTAssertGreaterThan(hypot(after[i].x - after[j].x, after[i].y - after[j].y), 27) } }
            }
        }
        let far = [CGPoint(x: 0, y: 100), CGPoint(x: 100, y: 0)]; XCTAssertEqual(spread(far, apart: 32, within: 147), far)
    }
    func testScaleBar() {
        XCTAssertEqual([1, 1.9, 2, 4.99, 7, 99, 100, 340, 730, 41_000].map(PlaceDrawing.round), [1, 1, 2, 2, 5, 50, 100, 200, 500, 20_000])
    }
    @MainActor func testEmptyMapsAreNotKept() {
        func picture(_ draw: (CGContext) -> Void) -> UIImage { UIGraphicsImageRenderer(size: CGSize(width: 250, height: 160)).image { c in UIColor(white: 0.96, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 250, height: 160)); draw(c.cgContext) } }
        XCTAssertTrue(MapPictures.isBlank(picture { _ in }))
        XCTAssertTrue(MapPictures.isBlank(picture { c in c.setStrokeColor(gray: 0.9, alpha: 1); for x in stride(from: 0, to: 250, by: 20) { c.stroke(CGRect(x: x, y: -5, width: 20, height: 200), width: 0.5) } }), "the grid of an empty map")
        XCTAssertFalse(MapPictures.isBlank(picture { c in c.setFillColor(red: 0.7, green: 0.85, blue: 0.6, alpha: 1); c.fill(CGRect(x: 20, y: 20, width: 90, height: 60)) }))
    }
    func testSummary() {
        XCTAssertEqual(ChatMessage(mine: true, kind: .text, text: "geo:41.00824,28.97836;u=8;label=Meeting%20point", state: .sending).summary, "Location: Meeting point")
        XCTAssertEqual(ChatMessage(mine: true, kind: .text, text: "geo:41.00824,28.97836", state: .sending).summary, "Location")
        XCTAssertEqual(ChatMessage(mine: true, kind: .text, text: "see geo:41.00824,28.97836", state: .sending).summary, "see geo:41.00824,28.97836")
    }
}
