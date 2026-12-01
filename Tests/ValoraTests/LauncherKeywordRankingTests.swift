import XCTest
@testable import Valora

final class LauncherKeywordRankingTests: XCTestCase {
    private struct Row {
        let name: String
        let profile: SearchProfile
        var alias: String?

        init(_ name: String, keywords: Set<String> = [], alias: String? = nil) {
            self.name = name
            profile = SearchProfile(names: [name], settingsKeywords: keywords)
            self.alias = alias
        }
    }

    func testSettingsShareNameBucketsAndLimitAfterRanking() {
        let rows = [
            Row("文件夹操作设置"), Row("设置助手"), Row("键盘", keywords: ["设置键盘"]),
            Row("系统设置"), Row("隐私与安全", keywords: ["设置"]), Row("自选应用", alias: "设置")
        ]
        XCTAssertEqual(rank("设置", rows, limit: 4), ["自选应用", "隐私与安全", "设置助手", "键盘"])
        XCTAssertEqual(rank("设置", rows), ["自选应用", "隐私与安全", "设置助手", "键盘", "文件夹操作设置", "系统设置"])
    }

    func testKeywordPrefixAndPinyinInitialsWithoutMatchingAcrossFields() {
        let rows = [Row("声效", keywords: ["声音效果"]), Row("蓝牙", keywords: ["声音"]),
                    Row("显示器", keywords: ["原彩显示", "颜色"]), Row("Google Chrome")]
        XCTAssertEqual(rank("声音", rows), ["蓝牙", "声效"])
        XCTAssertEqual(rank("ycxs", rows), ["显示器"])
        XCTAssertEqual(rank("gc", rows), ["Google Chrome"])
        XCTAssertTrue(rank("显示颜色", rows).isEmpty)
    }

    private func rank(_ query: String, _ rows: [Row], limit: Int = 20) -> [String] {
        LauncherOrder.ranked(rows, query: .init(query), limit: limit, profile: \.profile, alias: \.alias).map(\.name)
    }
}
