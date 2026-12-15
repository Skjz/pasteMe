import Foundation

/// 一个版本「这一版的变化」（#88）：每条一句标题、一句怎么用，只写中文。
///
/// 内容写在仓库的 `Resources/WhatsNew.json`，打包进应用，发布时也作为附件传到 GitHub 发布页。更新窗口在安装之前显示它，
/// 那时附件还没有验签，可能是别人传的，所以这里只取纯文本：不解析 Markdown，超过字数的截断，读的大小也有上限
/// （`UpdateClient.whatsNew`）。
///
/// ```json
/// {
///   "version": "0.4.0",
///   "items": [
///     { "title": "⌘P 改为置顶", "detail": "选中条目按 ⌘P，它会一直排在「历史」最前面。", "symbol": "pin" }
///   ]
/// }
/// ```
public struct WhatsNew: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let title: String
        /// 一句怎么用，从发布说明里取的时候没有。
        public let detail: String?
        /// SF Symbol 的名字，没写时为 nil。认不出来时界面换成统一的圆点。
        public let symbol: String?

        public init(title: String, detail: String? = nil, symbol: String? = nil) {
            self.title = title
            self.detail = detail
            self.symbol = symbol
        }
    }

    /// 这份内容写的是哪个版本。从发布说明里取的时候没有。
    public let version: AppVersion?
    public let items: [Item]

    public init(version: AppVersion?, items: [Item]) {
        self.version = version
        self.items = items
    }

    /// 标题最多几个字。
    public static let titleLimit = 16
    /// 一句说明最多几个字。
    public static let detailLimit = 30
    /// 附件最多读多少字节。没有上限时，一个很大的附件会在显示之前把内存占满。
    public static let maximumSize = 16 * 1024
    /// 文件名：仓库里的 `Resources/WhatsNew.json`，应用包里的同名资源，发布页上的同名附件。
    public static let fileName = "WhatsNew.json"

    /// 读 `WhatsNew.json`。读不出来、或者没有 `items` 时为 nil（界面改用发布说明里的标题）；`items` 是空数组才是
    /// 「只修了问题」。缺标题的条目去掉，超过字数的截断，空白的说明和图标当作没有。
    public static func parse(_ data: Data) -> WhatsNew? {
        struct File: Decodable {
            struct Entry: Decodable {
                let title: String?
                let detail: String?
                let symbol: String?
            }
            let version: String?
            let items: [Entry]?
        }
        guard data.count <= maximumSize, let file = try? JSONDecoder().decode(File.self, from: data),
              let entries = file.items
        else { return nil }
        let parsed = entries.compactMap { entry -> Item? in
            guard let title = cleaned(entry.title, limit: titleLimit) else { return nil }
            let symbol = entry.symbol?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Item(title: title, detail: cleaned(entry.detail, limit: detailLimit), symbol: symbol?.isEmpty == false ? symbol : nil)
        }
        // 原文里有条目、却一条都读不出来（例如 `[{}]`）：文件坏了，不是「只修了问题」，当作没有这个文件。
        guard parsed.count > 0 || entries.isEmpty else { return nil }
        let items = parsed
        return WhatsNew(version: file.version.flatMap(AppVersion.init), items: items)
    }

    /// 发布页上没有 `WhatsNew.json` 的旧发布：从发布说明的「主要变化」一节里取每条加粗的标题，去掉工单号，不要说明。
    /// 取不到时为 nil。
    public static func titles(fromReleaseNotes notes: String) -> WhatsNew? {
        var inHighlights = false
        var titles: [Item] = []
        for line in notes.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                inHighlights = trimmed.contains("主要变化")
                continue
            }
            guard inHighlights, trimmed.hasPrefix("- **") || trimmed.hasPrefix("* **") else { continue }
            let rest = trimmed.dropFirst(4)
            guard let end = rest.range(of: "**") else { continue }
            var title = String(rest[..<end.lowerBound])
            // 「⌘P 改为置顶（#77）」：工单号对用户没有用。
            title = title.replacingOccurrences(of: #"\s*[（(]\s*#\d+(\s*[、,，]\s*#\d+)*\s*[)）]"#, with: "", options: .regularExpression)
            if let title = cleaned(title, limit: titleLimit) { titles.append(Item(title: title)) }
        }
        return titles.isEmpty ? nil : WhatsNew(version: nil, items: titles)
    }

    /// 去掉首尾空白，换行换成空格，超过 `limit` 个字时截断并加「…」。空的为 nil。
    static func cleaned(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let line = text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}
