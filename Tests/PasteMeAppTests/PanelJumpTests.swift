import Foundation
import Testing
@testable import PasteMeApp
import PasteMeCore

/// ⌘← 到开头，⌥← ⌥→ 翻一屏（#90）。「历史」平常只读最新的 200 条，移到、翻到、滚到已读的最后一张时往后接着读。
@MainActor
@Suite struct PanelJumpTests {
    let store: ClipStore
    let model: HistoryModel
    /// 从旧到新：`ids[0]` 是最早复制的。每三条里有一条的文字以 x 开头。
    let ids: [Int64]
    static let count = 1_000

    init() throws {
        store = try ClipStore(path: ":memory:")
        var ids: [Int64] = []
        for index in 0..<Self.count {
            let text = (index % 3 == 0 ? "x" : "y") + "\(index)"
            ids.append(try store.insert(ClipContent(kind: .text, text: text), source: nil, at: Date(timeIntervalSince1970: Double(index))))
        }
        self.ids = ids
        model = HistoryModel(store: store)
        model.didShow()
    }

    private var selectedIndex: Int? {
        model.items.firstIndex { $0.id == model.selectedID }
    }

    /// 一直往后移：整个历史都读得到，停在最早的一条。重新读取以后还是这些条目，选中的不变。
    @Test func movingOnReadsTheWholeHistory() {
        #expect(model.items.count == 200)
        for _ in 0..<Self.count { model.moveSelection(by: 1) }
        #expect(model.selectedID == ids[0])
        #expect(model.items.map(\.id) == Array(ids.reversed()))
        model.reload()
        #expect(model.items.map(\.id) == Array(ids.reversed()) && model.selectedID == ids[0])
    }

    @Test func commandLeftGoesBackToTheNewestAndTheUsualBatch() {
        model.moveSelection(by: 250)
        #expect(model.items.count > 250)
        // 选中项只变一次，直接是第一条：预览开着时不会先读别的。
        var selections: [Int64?] = []
        model.onSelectionChange = { [model] in selections.append(model.selectedID) }
        model.selectFirst()
        #expect(selections == [ids.last])
        #expect(model.items.count == 200 && model.items.first?.id == ids.last)
        #expect(model.scrollJump?.id == ids.last)
        // 已经在最前面时也滚一次：用触控板滚到了后面时要回来。
        let serial = model.scrollJump?.serial
        model.selectFirst()
        #expect(model.scrollJump?.serial != serial)
    }

    @Test func optionArrowsMoveOneScreenAndStopAtTheEnds() {
        model.cardsPerPage = 5
        model.movePage(by: 1)
        #expect(selectedIndex == 5)
        model.movePage(by: -1)
        #expect(selectedIndex == 0)
        model.movePage(by: -1)
        #expect(selectedIndex == 0)

        model.moveSelection(by: Self.count)
        #expect(model.selectedID == ids[0])
        model.movePage(by: 1)
        #expect(model.selectedID == ids[0])
    }

    @Test func pagingKeepsTheSelectedCardInTheSameSlotOnScreen() {
        model.cardsPerPage = 5
        model.moveSelection(by: 7)
        model.firstVisibleCard = 5
        model.movePage(by: 1)
        #expect(selectedIndex == 12)
        // 选中的是屏幕上第 3 格，翻过去以后最左边一张是第 10 张。
        #expect(model.scrollJump?.id == model.items[10].id)
    }

    @Test func optionRightReadsOnPastTheLoadedPart() {
        model.cardsPerPage = 5
        model.moveSelection(by: 198)
        model.movePage(by: 1)
        #expect(selectedIndex == 203)
        #expect(model.items.count > 200)
        // 新读的接在后面，前面的不变。
        #expect(model.items.first?.id == ids.last)
        #expect(Set(model.items.map(\.id)).count == model.items.count)
    }

    @Test func arrowRightAtTheLoadedEndReadsOn() {
        model.moveSelection(by: 199)
        model.moveSelection(by: 1)
        #expect(selectedIndex == 200)
        #expect(model.selectedID == ids[Self.count - 201])
    }

    @Test func scrollingToTheLastCardReadsOn() {
        model.cardAppeared(model.items[100].id)
        #expect(model.items.count == 200)
        model.cardAppeared(model.items[199].id)
        #expect(model.items.count == 400)
        // ⌘← 刚让列表变短时，原来滚动位置上的最后一张会报出现：不读。
        model.selectFirst()
        model.cardAppeared(model.items[199].id)
        #expect(model.items.count == 200)
    }

    @Test func cardsPerScreenFollowTheListWidth() {
        let pitch = ClipCardView.size.width + HistoryView.cardSpacing
        let threeCards = 30 + 3 * pitch - HistoryView.cardSpacing
        #expect(HistoryView.cardsPerScreen(width: threeCards) == 3)
        #expect(HistoryView.cardsPerScreen(width: threeCards - 1) == 2)
        #expect(HistoryView.cardsPerScreen(width: 10) == 1)
    }

    /// Pinboard 整个读出来：⌘← 选中第一张、滚回最前面，往后移到最后一张就停住。
    @Test func pinboardsAreReadWholeAndStopAtTheEnds() throws {
        let board = try store.createPinboard(name: "工作", color: .blue)
        for index in 0..<3 { try store.pin(ids[index], to: board.id) }
        model.reloadPinboards()
        model.showTab(board.id)
        let cards = model.items.map(\.id)
        #expect(cards.count == 3)
        model.moveSelection(by: 5)
        #expect(model.selectedID == cards[2] && model.items.map(\.id) == cards)
        model.selectFirst()
        #expect(model.selectedID == cards[0] && model.scrollJump?.id == cards[0])
    }

    /// 往后读了几百条以后，面板开着又记下了新条目：选中的还是原来那条，后面读出来的也还在（Codex 审计 PR #95）。
    @Test func aNewClipWhileFurtherBackKeepsTheSelection() throws {
        model.moveSelection(by: 250)
        let selected = model.selectedID, count = model.items.count
        try store.insert(ClipContent(kind: .text, text: "new"), source: nil, at: Date(timeIntervalSince1970: 10_000))
        model.reload()
        #expect(model.items.first?.preview == "new")
        #expect(model.selectedID == selected && selectedIndex == 251)
        #expect(model.items.count == count)
    }

    /// 在后面用 ⌘N 新建：新条目在最前面、被选中。
    @Test func newTextWhileFurtherBackSelectsIt() {
        model.moveSelection(by: 250)
        model.addText("刚写的", rtf: nil, title: nil)
        let first = model.items.first
        #expect(first?.preview == "刚写的")
        #expect(model.selectedID == first?.id)
    }

    /// 选中的条目自己被再复制了一次：它到了最前面，选中的还是它（Codex 第二轮审计）。
    @Test func copyingTheSelectedClipAgainFollowsIt() throws {
        model.moveSelection(by: 250)
        let selected = try #require(model.selectedItem)
        let text = try #require(selected.preview)
        try store.insert(ClipContent(kind: .text, text: text), source: nil, at: Date(timeIntervalSince1970: 10_000))
        model.reload()
        #expect(model.selectedID == selected.id && model.items.first?.id == selected.id)
    }

    /// 往后移 250 张删掉一条、⌘← 回到开头、⌘Z：放回的条目在读出的 200 条以外，多读到它后面 100 条，选中它、放到屏幕中间。
    /// 置顶的条目全部读出，不占这 200 条。
    @Test(arguments: [0, 1, 30, 220])
    func undoingFurtherBackShowsTheRestoredClip(pinned: Int) throws {
        for index in 0..<pinned { try store.setPinnedToTop(true, id: ids[Self.count - 1 - index]) }
        model.reload()
        model.selectFirst()
        model.moveSelection(by: pinned + 250)
        let deleted = try #require(model.selectedID)
        model.delete()
        model.selectFirst()
        #expect(model.items.count == pinned + 200 && !model.items.contains { $0.id == deleted })
        let jumps = model.jumpToSelectionCount
        model.undoDelete()
        #expect(model.selectedID == deleted && selectedIndex == pinned + 250)
        #expect(model.items.count == pinned + 350)
        #expect(model.jumpToSelectionCount == jumps + 1)
        // 还能接着往后读。
        model.moveSelection(by: 100)
        #expect(selectedIndex == pinned + 350)
    }

    /// 「在历史里查看」第 200 张：它正好是平常读出的最后一张，后面接着读，放到屏幕中间时右边才有卡片。
    /// 第 301 张在读出的 200 条以外，读到它后面 100 条。
    @Test(arguments: [199, 300])
    func showingAClipInHistoryReadsPastIt(index: Int) throws {
        let target = ids[Self.count - 1 - index]
        model.query = try #require(try store.item(id: target)?.preview)
        #expect(model.selectedID == target && model.items.count < 200)
        model.showInHistory()
        #expect(model.query.isEmpty && model.selectedID == target && selectedIndex == index)
        #expect(model.items.count == 400)
        #expect(model.items.map(\.id) == Array(ids.reversed().prefix(400)))
    }

    /// 搜索 x 时往后读了一段，再用 ⌘N 新建一条不含 x 的文本：清空搜索，新条目在列表里、被选中，读取条数回到平常的。
    @Test func newTextThatDoesNotMatchTheSearchClearsIt() {
        model.query = "x"
        model.moveSelection(by: 250)
        #expect(model.items.count > 250)
        model.addText("只有 y", rtf: nil, title: nil)
        #expect(model.query.isEmpty)
        #expect(model.selectedItem?.preview == "只有 y")
        #expect(model.items.count == 200)
    }

    /// 一屏 5 张、从第 190 张往后翻：落在第 194 张，屏幕上到第 199 张，要接着往后读。
    @Test func pagingFromJustBeforeTheMarginReadsOn() {
        model.cardsPerPage = 5
        model.moveSelection(by: 189)
        model.movePage(by: 1)
        #expect(selectedIndex == 194)
        #expect(model.items.count > 200)
    }

    /// 翻页时多读一屏：目标还在已读范围里，但离末尾不到一屏时也接着读。
    @Test func pagingReadsOneMoreScreenAhead() {
        model.cardsPerPage = 5
        model.moveSelection(by: 190)
        model.movePage(by: 1)
        #expect(selectedIndex == 195)
        #expect(model.items.count > 200)
    }

    // MARK: - Codex 第三轮审查（PR #95）

    /// 预览开着、改过的文字和另一条相同：翻页改选中项时预览先保存、合并掉一条，列表变短。不能接着拿旧下标取卡片；
    /// 选中的被合并掉了时改选留下的那条（预览接着显示它），不落到第一张上，也不往被删掉的卡片上滚。
    @Test func pagingWhileThePreviewMergesTwoClipsSelectsTheOneLeft() throws {
        let store = try ClipStore(path: ":memory:")
        let oldest = try store.insert(ClipContent(kind: .text, text: "B"), source: nil, at: Date(timeIntervalSince1970: 1))
        let edited = try store.insert(ClipContent(kind: .text, text: "A"), source: nil, at: Date(timeIntervalSince1970: 2))
        let newest = try store.insert(ClipContent(kind: .text, text: "C"), source: nil, at: Date(timeIntervalSince1970: 3))
        let model = HistoryModel(store: store)
        model.didShow()
        // 一屏一张：翻过去以后放在最左边的就是要选中的那张，正好是被合并掉的。
        model.cardsPerPage = 1
        model.moveSelection(by: 1)
        #expect(model.selectedID == edited)
        model.onSelectionChange = { [model] in
            if model.selectedID == oldest { model.saveEdits(of: edited, text: "B", rtf: nil, title: nil) }
        }
        model.movePage(by: 1)
        #expect(model.items.map(\.id) == [newest, edited])
        #expect(model.selectedID == edited)
        let jump = try #require(model.scrollJump)
        #expect(model.items.contains { $0.id == jump.id })
    }

    /// Pinboard 里搜索 x 时用 ⌘N 新建一条不含 x 的文本：清空搜索，新条目在列表里、被选中。
    @Test func newTextInAPinboardThatDoesNotMatchTheSearchClearsIt() throws {
        let board = try store.createPinboard(name: "工作", color: .blue)
        try store.pin(ids[0], to: board.id)
        model.reloadPinboards()
        model.showTab(board.id)
        model.query = "x"
        model.addText("只有 y", rtf: nil, title: nil)
        #expect(model.query.isEmpty)
        let added = try #require(model.items.first { $0.preview == "只有 y" })
        #expect(model.selectedID == added.id)
    }

    /// Pinboard 里移出中间的一条、再搜索别的、⌘Z：放回的条目不符合搜索，清空搜索后选中它，不是第一张。
    @Test func undoingInAPinboardWhileSearchingShowsTheRestoredClip() throws {
        let board = try store.createPinboard(name: "工作", color: .blue)
        for index in 0..<3 { try store.pin(ids[index], to: board.id) }
        model.reloadPinboards()
        model.showTab(board.id)
        let y = try #require(model.items.first { $0.id == ids[1] })
        #expect(model.items.first?.id != ids[1] && model.items.last?.id != ids[1])
        model.delete(y)
        model.query = "x"
        model.undoDelete()
        #expect(model.query.isEmpty)
        #expect(model.selectedID == ids[1])
        #expect(model.items.contains { $0.id == ids[1] })
    }

    /// Pinboard 里移出乙、把丙改成和乙一样（合并掉乙），搜索、⌘Z：乙放不回来，不清空搜索，也不选一个不存在的条目。
    /// 不然回车、⌘⌫ 会作用到第一张上。
    @Test func undoingTheRemovalOfAMergedClipChangesNothing() throws {
        let board = try store.createPinboard(name: "工作", color: .blue)
        for index in 0..<3 { try store.pin(ids[index], to: board.id) }
        model.reloadPinboards()
        model.showTab(board.id)
        let removed = try #require(model.items.first { $0.id == ids[1] })
        model.delete(removed)
        model.saveEdits(of: ids[2], text: "y1", rtf: nil, title: nil)
        #expect(try store.item(id: ids[1]) == nil)
        model.query = "y1"
        #expect(model.items.map(\.id) == [ids[2]])
        model.undoDelete()
        #expect(model.query == "y1")
        #expect(model.selectedID == ids[2])
    }

    /// 选中最后一张，右键删掉它前面的一张：选中的还是原来那张，不跑到另一边的邻居上。
    @Test func deletingTheCardBeforeTheSelectedOneKeepsTheSelection() throws {
        model.moveSelection(by: Self.count)
        let before = try #require(model.items.first { $0.id == ids[1] })
        model.delete(before)
        #expect(model.selectedID == ids[0])
        #expect(model.selectedItem?.id == ids[0])
    }

    /// 删掉已读部分的最后一张、后面还有没读的：选中补上来的那张，不是前一张。
    @Test func deletingTheLastLoadedCardSelectsTheOneThatTakesItsPlace() throws {
        let last = try #require(model.items.last)
        #expect(last.id == ids[Self.count - 200])
        model.delete(last)
        #expect(model.selectedID == ids[Self.count - 201])
    }

    /// 置顶的（351 条）比平常读的 200 条还多：置顶的全部读出，没置顶的照样读 200 条，移到最后一张还能接着往后读（Codex 第四轮审查）。
    @Test func morePinnedClipsThanABatchStillReadsOn() throws {
        let pinned = 351
        for index in 0..<pinned { try store.setPinnedToTop(true, id: ids[Self.count - 1 - index]) }
        model.reload()
        #expect(model.items.count == pinned + 200)
        model.selectFirst()
        model.moveSelection(by: pinned + 200)
        #expect(selectedIndex == pinned + 200 && model.items.count > pinned + 201)
        #expect(Set(model.items.map(\.id)).count == model.items.count)
    }

    // MARK: - Codex 第五轮审查（PR #95）

    /// 第二天筛选「昨天」（第一天的 300 条），读出最新的 200 条，选中最后一张，过了午夜（「昨天」变成第二天）再按 → 或 ⌥→：
    /// 往后接着读的还是第一天的，列表里不会是两天的条目拼在一起（Codex 第五、七轮审查）。
    @Test(arguments: [false, true])
    func movingOnPastMidnightKeepsTheListToOneDay(byPage: Bool) throws {
        let days = try TwoDays(first: 300, second: 300)
        let model = days.model
        model.cardsPerPage = 5
        model.filters.timeRange = .yesterday
        #expect(model.items.map(\.id) == Array(days.firstDay[100...].reversed()))
        model.moveSelection(by: 199)
        #expect(model.selectedID == days.firstDay[100])
        try days.passMidnight()
        if byPage { model.movePage(by: 1) } else { model.moveSelection(by: 1) }
        #expect(model.items.map(\.id) == Array(days.firstDay.reversed()))
        #expect(model.selectedID == days.firstDay[byPage ? 95 : 99])
    }

    /// 一屏 5 张、屏幕从第 6 张开始、选中第 8 张，预览里把它改成第 13 张的文字，⌥→：第 13 张被合并掉，选中的还是第 8 张，
    /// 列表不翻过去，第 8 张留在原来的格子里（最左边还是第 6 张），不被滚出屏幕，也不回到最前面。
    @Test func pagingWhenTheTargetIsMergedKeepsTheSelectedCardOnScreen() throws {
        let store = try ClipStore(path: ":memory:")
        var ids: [Int64] = []
        for index in 0..<15 {
            ids.append(try store.insert(ClipContent(kind: .text, text: "c\(index)"), source: nil, at: Date(timeIntervalSince1970: Double(index))))
        }
        let model = HistoryModel(store: store)
        model.didShow()
        model.cardsPerPage = 5
        model.moveSelection(by: 7)
        model.firstVisibleCard = 5
        // 列表从新到旧：第 n 张是 ids[15 - n]。
        let sixth = ids[9], eighth = ids[7], thirteenth = ids[2]
        #expect(model.selectedID == eighth)
        model.onSelectionChange = { [model] in
            if model.selectedID == thirteenth { model.saveEdits(of: eighth, text: "c2", rtf: nil, title: nil) }
        }
        model.movePage(by: 1)
        #expect(!model.items.contains { $0.id == thirteenth })
        #expect(model.selectedID == eighth)
        #expect(model.scrollJump?.id == sixth)
    }

    /// 预览里把选中的第 251 张（或第 2 张）改成第一张的文字，⌘←：选中第一张时预览先保存、和它合并，留下的是改过的这条。
    /// 选中它、滚到它，不选也不滚向被删掉的那条。
    @Test(arguments: [1, 250])
    func jumpingToTheStartWhenTheFirstCardIsMergedSelectsTheOneLeft(start: Int) throws {
        model.moveSelection(by: start)
        let edited = try #require(model.selectedID)
        let newest = try #require(model.items.first), text = try #require(newest.preview)
        model.onSelectionChange = { [model] in
            if model.selectedID == newest.id { model.saveEdits(of: edited, text: text, rtf: nil, title: nil) }
        }
        model.selectFirst()
        #expect(try store.item(id: newest.id) == nil)
        #expect(model.selectedID == edited && model.items.first?.id == edited)
        #expect(model.scrollJump?.id == edited)
        #expect(model.items.count == 200)
    }

    /// 右键「添加标题」时先关掉预览，保存时这张正好被合并掉了：不进入编辑标题，也不选它。
    @Test func renamingACardTheClosingPreviewMergedAwayDoesNothing() throws {
        let store = try ClipStore(path: ":memory:")
        let target = try store.insert(ClipContent(kind: .text, text: "B"), source: nil, at: Date(timeIntervalSince1970: 1))
        let edited = try store.insert(ClipContent(kind: .text, text: "A"), source: nil, at: Date(timeIntervalSince1970: 2))
        let model = HistoryModel(store: store)
        model.didShow()
        let card = try #require(model.items.first { $0.id == target })
        model.onWillEditTitle = { [model] in model.saveEdits(of: edited, text: "B", rtf: nil, title: nil) }
        model.rename(card)
        #expect(model.titleEditingID == nil && model.selectedID == edited)
    }

    /// Pinboard 里搜索 x 时用 ⌘N 写下一条已经在这个 Pinboard 中间的文字：清空搜索，选中中间的那条，不是第一张。
    @Test func newTextThatIsAlreadyInThePinboardSelectsIt() throws {
        let board = try store.createPinboard(name: "工作", color: .blue)
        for index in 0..<3 { try store.pin(ids[index], to: board.id) }
        model.reloadPinboards()
        model.showTab(board.id)
        #expect(model.items.first?.id != ids[1] && model.items.last?.id != ids[1])
        model.query = "x"
        model.addText("y1", rtf: nil, title: nil)
        #expect(model.query.isEmpty)
        #expect(model.selectedID == ids[1])
        #expect(model.items.contains { $0.id == ids[1] })
    }

    // MARK: - Codex 第六轮审查（PR #95）

    /// 搜索「筛选」时预览里把甲改成乙的文字，再右键乙「编辑…」：保存时甲乙合并、乙被删掉，改过的甲不再符合搜索，
    /// 面板改选了丙（预览跟着换到丙）。要打开的是留下的甲（保存前预览里的那条），不是丙。
    @Test func openingAClipMergedAwayWhileSearchingOpensTheOneThatWasShown() throws {
        let store = try ClipStore(path: ":memory:")
        let a = try store.insert(ClipContent(kind: .text, text: "筛选甲"), source: nil, at: Date(timeIntervalSince1970: 3))
        try store.setTitle("保留", id: a)
        let b = try store.insert(ClipContent(kind: .text, text: "乙"), source: nil, at: Date(timeIntervalSince1970: 2))
        try store.setTitle("筛选乙", id: b)
        let c = try store.insert(ClipContent(kind: .text, text: "筛选丙"), source: nil, at: Date(timeIntervalSince1970: 1))
        let model = HistoryModel(store: store)
        model.didShow()
        model.query = "筛选"
        #expect(model.items.map(\.id) == [a, b, c] && model.selectedID == a)
        let card = try #require(model.items.first { $0.id == b })
        model.saveEdits(of: a, text: "乙", rtf: nil, title: "保留")
        #expect(model.selectedID == c)
        let opened = try #require(model.clipToOpen(card, after: a))
        #expect(opened.id == a && opened.title == "保留")
    }

    /// 预览里改了甲的标题，再右键甲「编辑…」：载入刚存的标题，不是右键时卡片上的旧标题，不然之后保存会把旧标题写回去。
    /// ⌘N 写下和乙相同的文字、起了标题，再右键乙时也一样。
    @Test func openingAClipReadsTheTitleSavedJustBefore() throws {
        let store = try ClipStore(path: ":memory:")
        let a = try store.insert(ClipContent(kind: .text, text: "甲"), source: nil, at: Date(timeIntervalSince1970: 2))
        try store.setTitle("旧标题", id: a)
        let b = try store.insert(ClipContent(kind: .text, text: "乙"), source: nil, at: Date(timeIntervalSince1970: 1))
        let model = HistoryModel(store: store)
        model.didShow()
        let cardA = try #require(model.items.first { $0.id == a })
        let cardB = try #require(model.items.first { $0.id == b })
        model.saveEdits(of: a, text: nil, rtf: nil, title: "新标题")
        #expect(model.clipToOpen(cardA, after: a)?.title == "新标题")
        model.addText("乙", rtf: nil, title: "起的标题")
        let opened = try #require(model.clipToOpen(cardB, after: nil))
        #expect(opened.id == b && opened.title == "起的标题")
    }

    /// 右键「添加标题」先关掉预览，关的时候存下了预览里改的标题：输入框里是这个新标题，不是右键时的。
    @Test func renamingAfterTheClosingPreviewSavedATitleStartsFromIt() throws {
        let card = try #require(model.items.first)
        model.onWillEditTitle = { [model] in model.saveEdits(of: card.id, text: nil, rtf: nil, title: "新标题") }
        model.rename(card)
        #expect(model.titleEditingID == card.id && model.titleDraft == "新标题")
    }

    /// 351 条全是置顶的，删掉一条、在搜索不到它时撤销：清空搜索，选中放回的这条。没置顶的一条都没有，
    /// 之后照样读最新的 200 条没置顶的，新复制的出现在列表里。
    @Test func newCopiesShowUpWhenEverythingElseIsPinned() throws {
        let store = try ClipStore(path: ":memory:")
        for index in 0..<351 {
            let id = try store.insert(ClipContent(kind: .text, text: "p\(index)"), source: nil, at: Date(timeIntervalSince1970: Double(index)))
            try store.setPinnedToTop(true, id: id)
        }
        let model = HistoryModel(store: store)
        model.didShow()
        model.moveSelection(by: 250)
        let deleted = model.selectedID
        model.delete()
        model.query = "完全不匹配的文字"
        model.undoDelete()
        #expect(model.query.isEmpty && model.items.count == 351 && model.selectedID == deleted)
        var copied: [Int64] = []
        for index in 0..<201 {
            copied.append(try store.insert(ClipContent(kind: .text, text: "新复制的\(index)"), source: nil, at: Date(timeIntervalSince1970: Double(1_000 + index))))
        }
        model.reload()
        // 没置顶的读最新的 200 条。
        #expect(model.items.filter { $0.pinnedToTopAt == nil }.map(\.id) == Array(copied[1...].reversed()))
    }

    // MARK: - 面板开着跨过午夜（Codex 第七、八轮审查，PR #95）

    /// 第二天筛选「昨天」，往后读到第一天的第 251 条，过了午夜又复制了一条、重新读取：整个换成第二天的 100 条。⌘← 也是。
    @Test(arguments: [false, true])
    func rereadingPastMidnightShowsTheNewDay(byJump: Bool) throws {
        let days = try TwoDays(first: 500, second: 100)
        let model = days.model
        model.filters.timeRange = .yesterday
        model.moveSelection(by: 250)
        #expect(model.selectedID == days.firstDay[249])
        try days.passMidnight()
        if byJump {
            model.selectFirst()
        } else {
            _ = try days.store.insert(ClipContent(kind: .text, text: "新的一天"), source: nil, at: days.clock.now)
            model.reload()
        }
        #expect(model.items.map(\.id) == Array(days.secondDay.reversed()))
        #expect(model.selectedID == days.secondDay.last)
    }

    /// 筛选「最近 7 天」，往后移到第 501 条，过了午夜又复制了一条：选中的那条还在最近 7 天里，重新读取后还选中它，
    /// 不跳到刚复制的那条上（Codex 第八轮审查的严重问题）。
    @Test func rereadingPastMidnightKeepsASelectionThatStillMatches() throws {
        let days = try TwoDays(first: 500, second: 100)
        let model = days.model
        model.filters.timeRange = .last7Days
        model.moveSelection(by: 500)
        let selected = days.firstDay[99]
        #expect(model.selectedID == selected)
        try days.passMidnight()
        let copied = try days.store.insert(ClipContent(kind: .text, text: "新的一天"), source: nil, at: days.clock.now)
        model.reload()
        #expect(model.items.first?.id == copied)
        #expect(model.selectedID == selected && model.items.contains { $0.id == selected })
    }
}

/// 本地时区里相邻的两天，中午之前各复制了 `first`、`second` 条（从旧到新），时钟停在第二天中午，面板已经呼出。
@MainActor
struct TwoDays {
    let store: ClipStore
    let firstDay: [Int64]
    let secondDay: [Int64]
    let clock: TestClock
    let model: HistoryModel
    private let secondNoon: Date

    init(first: Int, second: Int) throws {
        store = try ClipStore(path: ":memory:")
        // 按本地时区取中午：取一个固定的时间戳的话，有的时区里它正好是午夜。
        secondNoon = try #require(Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 12)))
        let firstNoon = try #require(Calendar.current.date(byAdding: .day, value: -1, to: secondNoon))
        var firstDay: [Int64] = []
        for index in 0..<first {
            firstDay.append(try store.insert(ClipContent(kind: .text, text: "a\(index)"), source: nil, at: firstNoon.addingTimeInterval(Double(index - first))))
        }
        var secondDay: [Int64] = []
        for index in 0..<second {
            secondDay.append(try store.insert(ClipContent(kind: .text, text: "b\(index)"), source: nil, at: secondNoon.addingTimeInterval(Double(index - second))))
        }
        self.firstDay = firstDay
        self.secondDay = secondDay
        let clock = TestClock(secondNoon)
        self.clock = clock
        model = HistoryModel(store: store, now: { clock.now })
        model.didShow()
    }

    /// 面板开着跨过午夜，到了第三天中午：「昨天」变成第二天。不重新读取。
    func passMidnight() throws {
        clock.now = try #require(Calendar.current.date(byAdding: .day, value: 1, to: secondNoon))
    }
}

/// 测试里改得了的「现在」。
final class TestClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}
