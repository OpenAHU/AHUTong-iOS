import XCTest
@testable import AHUTong

final class CampusNoticeTests: XCTestCase {
    func testCampusPagesOnlyAcceptSameSourceArticlesAndDeduplicate() throws {
        let html = """
        <ul class='news_list list2'><li class='news'>
         <span class='news_title'><a href='/2026/0110/c10314a42/page.htm' title='考试 &amp; 成绩'>考试…</a></span>
         <span class='news_meta'>2026-01-10</span>
        </li></ul>
        """
        let link = #"/2026/0110/c10314a42/page.htm"#
        let data = Data((html + html + html.replacingOccurrences(of: link, with: "https://wrong.example" + link)).utf8)
        let list = try CampusNoticeSource.parse(data, channel: .academic)
        XCTAssertEqual(list.map(\.title), ["考试 & 成绩"])
        XCTAssertEqual(list.first?.url.host, "jwc.ahu.edu.cn")
        XCTAssertNil(NoticeChannel.academic.article("/2026/0110/c9577a42/page.htm"))
        XCTAssertNil(NoticeChannel.campus.article("https://www.ahu.edu.cn@wrong.example" + link))
        XCTAssertNil(NoticeChannel.campus.article("javascript:void(0)"))
        XCTAssertNil(NoticeChannel.graduate.article("//www.ahu.edu.cn" + link))
    }

    func testGraduatePageSupportsMobileArticleAndRejectsChallengePage() throws {
        let html = """
        <ul class="wp_article_list"><li class="list_item i1">
          <span class="Article_Title"><a href="/2026/0210/c9577a12/pagem.htm"><b>研究生</b>公告</a></span>
          <span class="Article_PublishDate">2026-02-10</span>
        </li></ul>
        """
        let list = try CampusNoticeSource.parse(Data(html.utf8), channel: .graduate)
        XCTAssertEqual(list.first?.title, "研究生公告")
        XCTAssertEqual(list.first?.date, "2026-02-10")
        XCTAssertThrowsError(try CampusNoticeSource.parse(Data("<html><title>校方验证</title></html>".utf8), channel: .graduate))
    }
}
