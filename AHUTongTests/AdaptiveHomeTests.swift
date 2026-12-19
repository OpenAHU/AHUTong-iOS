import SwiftUI
import XCTest
@testable import AHUTong

@MainActor
final class AdaptiveHomeTests: XCTestCase {
    func testNarrowAndExpandedLayoutsKeepBothSectionsVisible() throws {
        let sample = HomeCourseSummary(title: "下节课是", headline: "高等数学（下）", detail: "还有 40 分钟", focusedCourseID: "1")
        for (width, height, sizeClass, isWide) in [
            (320.0, 620.0, UserInterfaceSizeClass.compact, false),
            (754.0, 530.0, .regular, true),
            (346.0, 380.0, .compact, false)
        ] {
            let home = AdaptiveHomeContent(editing: false) {
                HomeDayHeader(referenceDate: Date(), summary: sample, refreshAnimation: 0, onOpenSchedule: {}) {
                    Label("年度报告", systemImage: "paperplane.fill").font(.subheadline)
                }
            } cards: {
                HStack {
                    ToolCard(title: "校园卡") { Image(systemName: "creditcard") }
                    ToolCard(title: "查成绩") { Image(systemName: "book") }
                }.padding(.horizontal, 16)
            }
            .environment(\.horizontalSizeClass, sizeClass)
            .frame(width: width)
            .background(Color(uiColor: .systemBackground))
            let renderer = ImageRenderer(content: home)
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size.width, width, accuracy: 1)
            XCTAssertLessThanOrEqual(image.size.height, height)
            XCTAssertEqual(AdaptiveHomeContentLayout.sideBySide(width: sizeClass, type: .large, editing: false), isWide)
            let attachment = XCTAttachment(image: image)
            attachment.name = "home-\(Int(width))"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testEditingAndAccessibilityKeepOneColumnOnWideDisplays() {
        XCTAssertFalse(AdaptiveHomeContentLayout.sideBySide(width: .regular, type: .accessibility1, editing: false))
        XCTAssertFalse(AdaptiveHomeContentLayout.sideBySide(width: .regular, type: .medium, editing: true))
    }
}
