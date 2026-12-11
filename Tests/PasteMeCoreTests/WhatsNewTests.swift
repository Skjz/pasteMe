import Foundation
import Testing
@testable import PasteMeCore

/// 「这一版的变化」（#88）：仓库里的 `WhatsNew.json` 要写短，发布页上的附件没验签，只当纯文本、截断、限大小。
@Suite struct WhatsNewTests {
    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// 仓库里这一版的内容：能解析，每条都有标题和说明，标题不超过 16 个字，说明不超过 30 个字。超了就失败，逼着写短。
    @Test func theFileInTheRepositoryIsShortEnough() throws {
        let data = try Data(contentsOf: Self.repository.appendingPathComponent("Resources/WhatsNew.json"))
        struct Raw: Decodable {
            struct Item: Decodable {
                let title: String
                let detail: String
                let symbol: String?
            }
            let version: String
            let items: [Item]
        }
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        #expect(AppVersion(raw.version) != nil)
        for item in raw.items {
            #expect(item.title.count <= WhatsNew.titleLimit, "标题太长：\(item.title)")
            #expect(item.detail.count <= WhatsNew.detailLimit, "说明太长：\(item.detail)")
            #expect(!item.title.contains("#"), "标题不带工单号：\(item.title)")
        }
        #expect(data.count <= WhatsNew.maximumSize)
        let parsed = try #require(WhatsNew.parse(data))
        #expect(parsed.items.count == raw.items.count)
    }

    @Test func missingFieldsAreDroppedAndLongTextIsCut() throws {
        let json = """
        {"version": "0.4.0", "items": [
          {"title": "一二三四五六七八九十一二三四五六七八", "detail": "  ", "symbol": " "},
          {"detail": "没有标题的这条去掉"},
          {"title": "第二条\\n换行", "detail": "\(String(repeating: "长", count: 40))", "symbol": "pin"}
        ]}
        """
        let parsed = try #require(WhatsNew.parse(Data(json.utf8)))
        #expect(parsed.version == AppVersion("0.4.0"))
        #expect(parsed.items.count == 2)
        #expect(parsed.items[0].title == "一二三四五六七八九十一二三四五…")
        #expect(parsed.items[0].title.count == WhatsNew.titleLimit)
        #expect(parsed.items[0].detail == nil && parsed.items[0].symbol == nil)
        #expect(parsed.items[1].title == "第二条 换行")
        #expect(parsed.items[1].detail?.count == WhatsNew.detailLimit)
        #expect(parsed.items[1].symbol == "pin")
    }

    @Test func noItemsMeansOnlyFixesAndGarbageIsNil() {
        #expect(WhatsNew.parse(Data(#"{"version": "0.4.1", "items": []}"#.utf8))?.items == [])
        // 没写 `items` 不是「只修了问题」，界面要改用发布说明里的标题（Codex 审计 PR #95）。
        #expect(WhatsNew.parse(Data(#"{"version": "0.4.1"}"#.utf8)) == nil)
        // 有条目却一条都读不出来：文件坏了，也不是「只修了问题」（Codex 第二轮审计）。
        #expect(WhatsNew.parse(Data(#"{"version": "0.4.1", "items": [{}]}"#.utf8)) == nil)
        #expect(WhatsNew.parse(Data("不是 JSON".utf8)) == nil)
        let huge = Data(#"{"items": [{"title": ""#.utf8) + Data(repeating: 0x61, count: WhatsNew.maximumSize) + Data(#""}]}"#.utf8)
        #expect(WhatsNew.parse(huge) == nil)
    }

    /// 旧的发布没有 `WhatsNew.json`：从「主要变化」里取加粗的标题，去掉工单号，别的小节不要。
    @Test func oldReleasesFallBackToTheBoldTitlesOfTheHighlights() throws {
        let notes = """
        ## 主要变化 / Highlights

        - **⌘P 改为置顶（#77）**：选中条目按 ⌘P，它会一直排在「历史」最前面。
          ⌘P now pins the selected entry.

        - **「在历史里查看」直接跳到那张卡片（#80, #81）**：从搜索结果里查看时……

        ## 安装与升级 / Install & Update

        - **首次安装 / First install**：见 README。
        """
        let parsed = try #require(WhatsNew.titles(fromReleaseNotes: notes))
        #expect(parsed.items.map(\.title) == ["⌘P 改为置顶", "「在历史里查看」直接跳到那张卡片"])
        #expect(parsed.items.allSatisfy { $0.detail == nil })
        #expect(WhatsNew.titles(fromReleaseNotes: "## 安装\n\n- **首次安装**") == nil)
    }

    @Test func theReleaseFindsItsWhatsNewAsset() throws {
        let json = """
        {"tag_name": "v0.4.0", "html_url": "https://github.com/Skjz/pasteMe/releases/tag/v0.4.0", "body": "",
         "assets": [
           {"name": "PasteMe-0.4.0.dmg", "browser_download_url": "https://example.test/PasteMe-0.4.0.dmg"},
           {"name": "WhatsNew.json", "browser_download_url": "https://example.test/WhatsNew.json"}
         ]}
        """
        let release = try #require(UpdateRelease.parse(latestRelease: Data(json.utf8)))
        #expect(release.whatsNew == URL(string: "https://example.test/WhatsNew.json"))
    }
}
