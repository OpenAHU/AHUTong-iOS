import XCTest
import UIKit
@testable import AHUTong

@MainActor
final class ComponentAppearanceTests: XCTestCase {
    func testPanKeepsBothEdgesCoveredAtMaximumParallaxInEveryRotation() {
        let image = CGSize(width: 1500, height: 900)
        let viewport = CGSize(width: 402, height: 874)
        for turn in 0...3 {
            let options = BackgroundAdjustments(motionEnabled: true, motionRange: 24, zoom: 1.8, turns: turn)
            let (size, travel) = options.placement(image: image, viewport: viewport)
            let pan = options.translated(from: .zero, by: CGSize(width: 5000, height: -5000),
                                         image: image, viewport: viewport)
            XCTAssertEqual(pan, CGSize(width: 1, height: -1))
            XCTAssertGreaterThanOrEqual(size.width / 2 - travel.width, viewport.width / 2 + 24)
            XCTAssertGreaterThanOrEqual(size.height / 2 - travel.height, viewport.height / 2 + 24)
        }
    }

    func testParallaxOffsetsOpposeViewerMotion() throws {
        let group = BackgroundParallax.effect(range: 12)
        let axes = try XCTUnwrap(group.motionEffects)
        for input: CGFloat in [-1, 0, 1] {
            let offset = UIOffset(horizontal: input, vertical: input)
            for (effect, key) in zip(axes, ["center.x", "center.y"]) {
                let values = effect.keyPathsAndRelativeValues(forViewerOffset: offset)
                let number = try XCTUnwrap(values?[key] as? NSNumber)
                XCTAssertEqual(number.doubleValue, -12 * Double(input), accuracy: 0.01)
            }
        }
    }

    func testDiscardAndSavePreserveOriginalPhotoAndRestoreEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "wallpaper-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let store = AppBackgroundStore(defaults: defaults, directory: root)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 100)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 100))
        }
        let data = try XCTUnwrap(image.pngData())
        let draft = try await store.prepare(data)
        XCTAssertNil(store.image)
        try await store.save(draft)
        let source = root.appendingPathComponent("photo.jpg")
        let original = try Data(contentsOf: source)
        var edit = BackgroundDraft(image: try XCTUnwrap(store.image), adjustments: store.adjustments)
        edit.adjustments.zoom = 2
        edit.adjustments.pan = CGSize(width: 0.3, height: -0.4)
        edit.adjustments.turns = 1
        edit.adjustments.mirrored = true
        edit.adjustments.saturation = 0.8
        edit.adjustments.blur = 7.5 / 3
        XCTAssertEqual(store.adjustments.zoom, 1)
        try await store.save(edit)
        let reopened = AppBackgroundStore(defaults: defaults, directory: root)
        XCTAssertEqual(reopened.adjustments, edit.adjustments)
        XCTAssertEqual(reopened.adjustments.blurPixels(at: 3), 7.5)
        for pixels in stride(from: CGFloat(0), through: 16, by: 0.5) {
            XCTAssertEqual(BackgroundAdjustments(blur: pixels / 3).blurPixels(at: 3), pixels)
        }
        XCTAssertEqual(BackgroundAdjustments(blur: 24).blurPixels(at: 2), 16)
        XCTAssertNotNil(reopened.image)
        XCTAssertEqual(try Data(contentsOf: source), original)
        try reopened.clear()
        XCTAssertNil(reopened.image)
        XCTAssertEqual(reopened.adjustments, BackgroundAdjustments())
    }
}
