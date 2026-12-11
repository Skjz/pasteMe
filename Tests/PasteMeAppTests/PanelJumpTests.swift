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

    @Test func commandRightSelectsTheLastEntryOfTheWholeHistory() throws {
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

    @Test func movingBeforeTheTailReadsEarlierEntries() {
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

    @Test func pagingBackBeforeTheTailReadsEarlierEntries() {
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
    @Test func aNewEntryWhileAtTheEndKeepsTheSameSliceAndSelection() throws {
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
        #expect(model.scrollJump?.id == first?.id && model.scrollJump?.edge == .leading)
    }

    /// 翻页时多读一屏：目标还在已读范围里，但离末尾不到一屏时也接着读。
    @Test func pagingReadsOneMoreScreenAhead() {
        model.cardsPerPage = 5
        model.moveSelection(by: 190)
        model.movePage(by: 1)
        #expect(selectedIndex == 195)
        #expect(model.items.count > 200)
    }
}

