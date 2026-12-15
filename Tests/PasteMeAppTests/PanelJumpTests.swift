import Foundation
import Testing
@testable import PasteMeApp
import PasteMeCore

/// ⌘← ⌘→ 到开头、末尾，⌥← ⌥→ 翻一屏（#90）。「历史」分批读：平常只读最新的 200 条，⌘→ 只读末尾的 200 条。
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

    @Test func commandRightSelectsTheLastClipOfTheWholeHistory() throws {
        #expect(model.items.count == 200)
        model.selectLast()
        #expect(model.selectedID == ids[0])
        #expect(model.items.last?.id == ids[0])
        // 只读末尾的一段。
        #expect(model.items.count == 200)
        #expect(model.items.first?.id == ids[199])
        #expect(model.scrollJump?.id == ids[0] && model.scrollJump?.edge == .trailing)
    }

    @Test func commandRightWhileSearchingSelectsTheLastResult() {
        model.query = "x"
        model.selectLast()
        #expect(model.selectedID == ids[0])
        #expect(model.items.allSatisfy { $0.preview?.hasPrefix("x") == true })
    }

    @Test func commandLeftGoesBackToTheNewestAndTheUsualBatch() {
        model.selectLast()
        model.selectFirst()
        #expect(model.selectedID == ids.last)
        #expect(model.items.count == 200 && model.items.first?.id == ids.last)
        #expect(model.scrollJump?.id == ids.last && model.scrollJump?.edge == .leading)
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

        model.selectLast()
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
        #expect(model.scrollJump?.id == model.items[10].id && model.scrollJump?.edge == .leading)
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

    @Test func movingBeforeTheTailReadsEarlierClips() {
        model.selectLast()
        let first = model.items.first?.id
        model.moveSelection(by: -199)
        #expect(model.selectedID == first && model.items.count == 200)
        model.moveSelection(by: -1)
        // 选中的是紧挨着的更新的一条，前面接着读了一段，视图直接把它放到左边。
        #expect(model.selectedID == ids[200])
        #expect(model.items.count > 200)
        #expect(model.scrollJump?.id == ids[200] && model.scrollJump?.edge == .leading)
        #expect(Set(model.items.map(\.id)).count == model.items.count)
    }

    @Test func pagingBackBeforeTheTailReadsEarlierClips() {
        model.cardsPerPage = 5
        model.selectLast()
        model.moveSelection(by: -198)
        #expect(selectedIndex == 1)
        model.movePage(by: -1)
        #expect(model.selectedID == ids[203])
    }

    @Test func readingEarlierAllTheWayBackStartsFromTheTopAgain() {
        model.selectLast()
        for _ in 0..<10 { model.moveSelection(by: -200) }
        #expect(model.selectedID == ids.last)
        #expect(model.items.count == Self.count)
        // 回到从头读以后，重新读列表还是同样的这些条目。
        model.reload()
        #expect(model.items.count == Self.count && model.items.first?.id == ids.last)
    }

    @Test func scrollingToTheLastCardReadsOn() {
        model.cardAppeared(model.items[100].id)
        #expect(model.items.count == 200)
        model.cardAppeared(model.items[199].id)
        #expect(model.items.count > 200)
    }

    @Test func cardsPerScreenFollowTheListWidth() {
        let pitch = ClipCardView.size.width + HistoryView.cardSpacing
        let threeCards = 30 + 3 * pitch - HistoryView.cardSpacing
        #expect(HistoryView.cardsPerScreen(width: threeCards) == 3)
        #expect(HistoryView.cardsPerScreen(width: threeCards - 1) == 2)
        #expect(HistoryView.cardsPerScreen(width: 10) == 1)
    }

    @Test func pinboardsAreReadWholeSoTheLastCardIsAlreadyThere() throws {
        let board = try store.createPinboard(name: "工作", color: .blue)
        try store.pin(ids[0], to: board.id)
        try store.pin(ids[1], to: board.id)
        model.reloadPinboards()
        model.showTab(board.id)
        model.selectLast()
        #expect(model.selectedID == model.items.last?.id && model.items.count == 2)
    }

    /// ⌘→ 之后面板开着又记下了新条目：这一段跟着原来的条目走，选中的还是原来那条（Codex 审计 PR #95）。
    @Test func aNewClipWhileAtTheEndKeepsTheSameSliceAndSelection() throws {
        model.selectLast()
        let before = model.items.map(\.id)
        try store.insert(ClipContent(kind: .text, text: "new"), source: nil, at: Date(timeIntervalSince1970: 10_000))
        model.reload()
        #expect(model.items.map(\.id) == before)
        #expect(model.selectedID == ids[0])
    }

    @Test func deletingTheFirstCardOfTheSliceKeepsTheRest() {
        model.selectLast()
        let rest = Array(model.items.dropFirst().map(\.id))
        model.moveSelection(by: -199)
        model.delete()
        #expect(Array(model.items.prefix(rest.count).map(\.id)) == rest)
    }

    /// ⌘N 在末尾那一段里新建：回到从头读，新条目在列表里、被选中。
    @Test func newTextAtTheEndGoesBackToTheTop() {
        model.selectLast()
        model.addText("刚写的", rtf: nil, title: nil)
        let first = model.items.first
        #expect(first?.preview == "刚写的")
        #expect(model.selectedID == first?.id)
        #expect(model.jumpToSelectionCount == 1)
    }

    /// ⌘→ 之后又复制了一次这一段第一条的内容：它挪到了历史最前面，选中的还是原来那条（Codex 第二轮审计）。
    @Test func copyingTheFirstOfTheSliceAgainKeepsTheSelection() throws {
        model.selectLast()
        try store.insert(ClipContent(kind: .text, text: "y199"), source: nil, at: Date(timeIntervalSince1970: 10_000))
        model.reload()
        #expect(model.selectedID == ids[0])
        #expect(model.items.last?.id == ids[0])
        #expect(model.selectedItem?.id == ids[0])
    }

    /// 选中的条目自己被再复制了一次：它到了最前面，回到从头读，选中的还是它。
    @Test func copyingTheSelectedClipAgainFollowsIt() throws {
        model.selectLast()
        model.moveSelection(by: -199)
        let selected = try #require(model.selectedID)
        try store.insert(ClipContent(kind: .text, text: "y199"), source: nil, at: Date(timeIntervalSince1970: 10_000))
        model.reload()
        #expect(model.selectedID == selected && model.items.first?.id == selected)
    }

    /// 在开头删掉一条、⌘→ 到末尾、⌘Z：放回的条目在这一段外面，列表回到开头并选中它。
    @Test func undoingAtTheEndShowsTheRestoredClip() {
        let newest = model.items.first?.id
        model.delete()
        model.selectLast()
        model.undoDelete()
        #expect(model.selectedID == newest)
        #expect(model.items.contains { $0.id == newest })
        #expect(model.selectedItem?.id == newest)
    }

    /// 搜索 x 时在末尾用 ⌘N 新建一条不含 x 的文本：清空搜索，新条目在列表里、被选中。
    @Test func newTextThatDoesNotMatchTheSearchClearsIt() {
        model.query = "x"
        model.selectLast()
        model.addText("只有 y", rtf: nil, title: nil)
        #expect(model.query.isEmpty)
        #expect(model.selectedItem?.preview == "只有 y")
    }

    /// ⌘→ 时选中项只变一次，直接是最后一条：预览开着时不会先把这一段的第一条读一遍。
    @Test func jumpingToTheEndSelectsOnlyTheLastCard() {
        var selections: [Int64?] = []
        model.onSelectionChange = { [model] in selections.append(model.selectedID) }
        model.selectLast()
        #expect(selections == [ids[0]])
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

    /// ⌘→ 以后选中最后一张，右键删掉它前面的一张：选中的还是原来那张，不跑到另一边的邻居上。
    @Test func deletingTheCardBeforeTheSelectedOneKeepsTheSelection() throws {
        model.selectLast()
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

    /// 有置顶的条目时，从中间一段往前读到开头以后，还能接着往后读。
    @Test func readingBackToTheTopWithAPinnedClipStillReadsOn() throws {
        try store.setPinnedToTop(true, id: ids[Self.count - 1])
        model.reload()
        model.moveSelection(by: 250)
        model.delete()
        model.selectFirst()
        model.undoDelete()
        model.moveSelection(by: -101)
        let loaded = model.items.count
        let index = try #require(selectedIndex)
        model.moveSelection(by: loaded - index)
        #expect(model.items.count > loaded)
    }

    /// 置顶的（351 条）比往前读到开头时读出的（350 条）还多：之后也还能接着往后读（Codex 第四轮审查）。
    @Test func readingBackToTheTopWithMorePinnedClipsThanLoadedStillReadsOn() throws {
        let pinned = 351
        for index in 0..<pinned { try store.setPinnedToTop(true, id: ids[Self.count - 1 - index]) }
        model.reload()
        // 从第一张开始数：第 250 张是置顶的。
        model.selectFirst()
        model.moveSelection(by: 250)
        #expect(model.selectedItem?.pinnedToTopAt != nil)
        model.delete()
        model.selectLast()
        model.undoDelete()
        // 放回的条目在中间一段里，往前移出这一段时读到开头。
        #expect(model.items.count < pinned)
        model.moveSelection(by: -101)
        // 回到从头读：置顶的全部读出，没置顶的至少 200 条。
        #expect(model.items.count >= pinned + 200)
        let loaded = model.items.count
        let index = try #require(selectedIndex)
        model.moveSelection(by: loaded - index)
        #expect(model.items.count > loaded)
    }

    // MARK: - Codex 第五轮审查（PR #95）

    /// 第二天筛选「昨天」（第一天的 300 条）、⌘→ 以后停在读出的这一段的第一张，过了午夜（「昨天」变成第二天）再按 ← 或 ⌥←：
    /// 往前接着读的还是第一天的，列表里不会是两天的条目拼在一起（Codex 第五、六轮审查）。
    @Test(arguments: [false, true])
    func movingBackPastMidnightKeepsTheListToOneDay(byPage: Bool) throws {
        let days = try TwoDays(first: 300, second: 300)
        let model = days.model
        model.cardsPerPage = 5
        model.filters.timeRange = .yesterday
        model.selectLast()
        #expect(model.items.map(\.id) == Array(days.firstDay[0..<200].reversed()))
        model.moveSelection(by: -199)
        #expect(model.selectedID == days.firstDay[199])
        try days.passMidnight()
        if byPage { model.movePage(by: -1) } else { model.moveSelection(by: -1) }
        #expect(model.items.map(\.id) == Array(days.firstDay.reversed()))
        // 往前移一张、一屏（5 张）。
        #expect(model.selectedID == days.firstDay[byPage ? 204 : 200])
    }

    /// 同上，往后：读出的是第一天最新的 200 条，选中最后一张，过了午夜再按 → 或 ⌥→：往后接着读的还是第一天的（Codex 第七轮审查）。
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

    /// ⌘→ 选中最后一张时预览先保存，正好和最后一张合并：滚到留下的那张，不滚向被删掉的。
    @Test func jumpingToTheEndWhenTheLastCardIsMergedScrollsToTheOneLeft() throws {
        let store = try ClipStore(path: ":memory:")
        let oldest = try store.insert(ClipContent(kind: .text, text: "B"), source: nil, at: Date(timeIntervalSince1970: 1))
        let edited = try store.insert(ClipContent(kind: .text, text: "A"), source: nil, at: Date(timeIntervalSince1970: 2))
        _ = try store.insert(ClipContent(kind: .text, text: "C"), source: nil, at: Date(timeIntervalSince1970: 3))
        let model = HistoryModel(store: store)
        model.didShow()
        model.moveSelection(by: 1)
        model.onSelectionChange = { [model] in
            if model.selectedID == oldest { model.saveEdits(of: edited, text: "B", rtf: nil, title: nil) }
        }
        model.selectLast()
        #expect(model.selectedID == edited && model.scrollJump?.id == edited)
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

    /// 201 条、选中第 3 张，预览里把它改成最后一张的文字，⌘→：要重新读末尾一段，选中最后一张时预览先保存、和它合并，
    /// 改选留下的第 3 张。之后不再改选读出的最后一张，滚到第 3 张。
    @Test func jumpingToTheEndThatRereadsWhenTheLastCardIsMergedKeepsTheOneLeft() throws {
        let store = try ClipStore(path: ":memory:")
        var ids: [Int64] = []
        for index in 0..<201 {
            ids.append(try store.insert(ClipContent(kind: .text, text: "c\(index)"), source: nil, at: Date(timeIntervalSince1970: Double(index))))
        }
        let model = HistoryModel(store: store)
        model.didShow()
        model.moveSelection(by: 2)
        let edited = ids[198], last = ids[0]
        #expect(model.selectedID == edited && !model.items.contains { $0.id == last })
        model.onSelectionChange = { [model] in
            if model.selectedID == last { model.saveEdits(of: edited, text: "c0", rtf: nil, title: nil) }
        }
        model.selectLast()
        #expect(!model.items.contains { $0.id == last })
        #expect(model.selectedID == edited && model.scrollJump?.id == edited)
    }

    /// 351 条全是置顶的，删掉一条、在搜索不到它时撤销（读它附近的一段），再往前读到开头：没置顶的一条都没有，
    /// 之后照样按至少 200 条没置顶的去读，新复制的出现在列表里。
    @Test func readingBackToTheTopWithOnlyPinnedClipsStillShowsNewCopies() throws {
        let store = try ClipStore(path: ":memory:")
        for index in 0..<351 {
            let id = try store.insert(ClipContent(kind: .text, text: "p\(index)"), source: nil, at: Date(timeIntervalSince1970: Double(index)))
            try store.setPinnedToTop(true, id: id)
        }
        let model = HistoryModel(store: store)
        model.didShow()
        model.moveSelection(by: 250)
        model.delete()
        model.query = "完全不匹配的文字"
        model.undoDelete()
        #expect(model.query.isEmpty && model.items.count < 351)
        model.moveSelection(by: -101)
        #expect(model.items.count == 351)
        var copied: [Int64] = []
        for index in 0..<201 {
            copied.append(try store.insert(ClipContent(kind: .text, text: "新复制的\(index)"), source: nil, at: Date(timeIntervalSince1970: Double(1_000 + index))))
        }
        model.reload()
        // 没置顶的读最新的 200 条。
        #expect(model.items.filter { $0.pinnedToTopAt == nil }.map(\.id) == Array(copied[1...].reversed()))
    }

    // MARK: - Codex 第七轮审查（PR #95）

    /// 选中第 1 张（或第 301 张），预览里把它改成最后一张的文字，⌘→：只读末尾一段，选中最后一张时预览先保存、和它合并，
    /// 留下的那张不在读出的这一段里。读它附近，选中它，不选这一段的第一张（1000 条时是第 801 张）。
    @Test(arguments: [(201, 0), (1_000, 0), (1_000, 300)])
    func jumpingToTheEndWhenTheLastCardIsMergedIntoAnEarlierOneSelectsIt(count: Int, start: Int) throws {
        let store = try ClipStore(path: ":memory:")
        var ids: [Int64] = []
        for index in 0..<count {
            ids.append(try store.insert(ClipContent(kind: .text, text: "c\(index)"), source: nil, at: Date(timeIntervalSince1970: Double(index))))
        }
        let model = HistoryModel(store: store)
        model.didShow()
        model.moveSelection(by: start)
        let edited = ids[count - 1 - start], last = ids[0]
        #expect(model.selectedID == edited)
        model.onSelectionChange = { [model] in
            if model.selectedID == last { model.saveEdits(of: edited, text: "c0", rtf: nil, title: nil) }
        }
        model.selectLast()
        #expect(!model.items.contains { $0.id == last })
        #expect(model.selectedID == edited && model.items.contains { $0.id == edited })
        // 第 1 张从头读；第 301 张只读它附近一段。
        #expect((model.items.first?.id == edited) == (start == 0))
        #expect(model.scrollJump?.id == edited)
    }

    /// 第一天 500 条、第二天 100 条，第二天筛选「昨天」，读出第一天最新的 200 条。过了午夜按 ⌘→：「昨天」换成了第二天，
    /// 整个按第二天读，选中第二天的最后一张；不拿第二天的条数和已读的条数比，停在第一天的第 200 张上。
    @Test func jumpingToTheEndPastMidnightReadsTheNewDay() throws {
        let days = try TwoDays(first: 500, second: 100)
        let model = days.model
        model.filters.timeRange = .yesterday
        #expect(model.items.map(\.id) == Array(days.firstDay[300...].reversed()))
        try days.passMidnight()
        model.selectLast()
        #expect(model.items.map(\.id) == Array(days.secondDay.reversed()))
        #expect(model.selectedID == days.secondDay[0])

        // ⌘→ 读了第一天末尾的 200 条（跳过 300 条）以后过了午夜，再按 ⌘→：第二天不到 200 条，从头读，不再跳过 300 条。
        let again = try TwoDays(first: 500, second: 100)
        again.model.filters.timeRange = .yesterday
        again.model.selectLast()
        try again.passMidnight()
        again.model.selectLast()
        #expect(again.model.items.map(\.id) == Array(again.secondDay.reversed()))
        #expect(again.model.selectedID == again.secondDay[0])
    }

    /// 同上，⌘→ 读了第一天末尾的 200 条（跳过 300 条），过了午夜又复制了一条、重新读取：整个换成第二天的 100 条，
    /// 不再跳过 300 条、一条都读不出来。⌘← 也换成新的一天。
    @Test func rereadingTheEndPastMidnightShowsTheNewDay() throws {
        let days = try TwoDays(first: 500, second: 100)
        let model = days.model
        model.filters.timeRange = .yesterday
        model.selectLast()
        #expect(model.items.map(\.id) == Array(days.firstDay[0..<200].reversed()))
        try days.passMidnight()
        _ = try days.store.insert(ClipContent(kind: .text, text: "新的一天"), source: nil, at: days.clock.now)
        model.reload()
        #expect(model.items.map(\.id) == Array(days.secondDay.reversed()))

        let again = try TwoDays(first: 300, second: 100)
        again.model.filters.timeRange = .yesterday
        try again.passMidnight()
        again.model.selectFirst()
        #expect(again.model.items.map(\.id) == Array(again.secondDay.reversed()))
        #expect(again.model.selectedID == again.secondDay.last)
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
