import AppKit
import Foundation
import SQLite3
import Testing
@testable import PasteMeApp
import PasteMeCore

/// 预览保存修改、跟着选中的卡片换内容（#10）：先记下预览的是哪一条再保存，保存时合并掉的、标题改过的条目重新读
/// （Codex 第六、七、八轮审查）。不开窗口，直接用 `PreviewState`，正文放在一个不上屏的 `NSTextView` 里；
/// `PreviewController` 按 `follow` 的结果换内容、关窗口的那一步这里测不到。
@MainActor
@Suite struct PreviewSavingTests {
    let store: ClipStore
    let model: HistoryModel
    let state = PreviewState()
    let textView = NSTextView()

    init() throws {
        store = try ClipStore(path: ":memory:")
        model = HistoryModel(store: store)
    }

    private func insert(_ text: String, title: String? = nil, at time: Double) throws -> Int64 {
        let id = try store.insert(ClipContent(kind: .text, text: text), source: nil, at: Date(timeIntervalSince1970: time))
        if let title { try store.setTitle(title, id: id) }
        return id
    }

    /// 预览 `id` 这一条（⌘N 新建时为 nil），把正文改成 `text`。
    private func edit(_ id: Int64?, to text: String) throws {
        if let id {
            let item = try #require(model.items.first { $0.id == id })
            state.load(item, content: model.content(of: id))
        } else {
            state.load(nil, content: nil)
        }
        state.textView = textView
        textView.string = text
        state.bodyEdited = true
    }

    /// 选中项一变预览就跟着换，`PreviewController.follow` 做的事。返回记下预览关没关的地方。
    private func followSelection(of model: HistoryModel) -> Closed {
        let closed = Closed()
        model.onSelectionChange = { [model, state] in
            switch state.follow(model.selectedItem, in: model) {
            case .stay: break
            case .show(let item, let content): state.load(item, content: content)
            case .close: closed.value = true
            }
        }
        return closed
    }

    private final class Closed { var value = false }

    /// 搜索「筛选」时预览里把甲改成乙的文字，再右键乙「编辑…」：保存时甲乙合并、乙被删掉，改过的甲不再符合搜索，
    /// 面板改选了丙，预览跟着换到丙。要打开的是保存前预览的甲，不是丙（Codex 第六轮审查的严重问题）。
    @Test func openingAClipMergedAwayWhileSearchingOpensTheOneThatWasShown() throws {
        let a = try insert("筛选甲", title: "保留", at: 3)
        let b = try insert("乙", title: "筛选乙", at: 2)
        let c = try insert("筛选丙", at: 1)
        model.didShow()
        model.query = "筛选"
        _ = followSelection(of: model)
        try edit(a, to: "乙")
        let card = try #require(model.items.first { $0.id == b })
        let opened = try #require(state.clipToOpen(card, savingFirst: true, in: model))
        #expect(model.selectedID == c && state.item?.id == c)
        #expect(opened.id == a && opened.title == "保留")
    }

    /// 预览里把甲改成乙的文字，再选中乙：保存时乙被合并掉，面板改选了留下的甲，预览不换到被删掉的乙。
    @Test func followingACardTheSavedEditsMergedAwayStaysOnTheOneLeft() throws {
        let a = try insert("甲", at: 2)
        let b = try insert("乙", at: 1)
        model.didShow()
        let closed = followSelection(of: model)
        try edit(a, to: "乙")
        model.selectedID = b
        #expect(model.selectedID == a && state.item?.id == a && !closed.value)
    }

    /// 没有合并时预览换到选中的那张，上一张的修改存下了。
    @Test func followingACardSavesTheEditsAndShowsIt() throws {
        let a = try insert("甲", at: 2)
        let b = try insert("乙", title: "问候", at: 1)
        model.didShow()
        let closed = followSelection(of: model)
        try edit(a, to: "改过的甲")
        model.selectedID = b
        #expect(state.item?.id == b && state.content?.text == "乙" && state.title == "问候" && !closed.value)
        #expect(try store.content(id: a)?.text == "改过的甲")
        #expect(model.selectedID == b)
    }

    /// 搜索「筛选」时把甲改得不再符合搜索，再选中丙：甲从列表里去掉了，预览和面板都是丙。
    @Test func followingACardWhenTheEditedOneLeavesTheSearchShowsIt() throws {
        let a = try insert("筛选甲", at: 3)
        _ = try insert("筛选乙", at: 2)
        let c = try insert("筛选丙", at: 1)
        model.didShow()
        model.query = "筛选"
        _ = followSelection(of: model)
        try edit(a, to: "甲")
        model.selectedID = c
        #expect(!model.items.contains { $0.id == a })
        #expect(model.selectedID == c && state.item?.id == c)
    }

    /// 筛选「最近 7 天」、往后移到第 500 条，预览里只改了标题，过了午夜再选中前面一张：没有合并，
    /// 面板选中的和预览显示的是同一条，回车、⌘⌫ 不会作用到别的条目上（Codex 第八轮审查的严重问题）。
    @Test func followingACardPastMidnightKeepsThePanelAndPreviewTogether() throws {
        let days = try TwoDays(first: 500, second: 100)
        let model = days.model
        model.filters.timeRange = .last7Days
        model.moveSelection(by: 500)
        let shown = try #require(model.selectedItem)
        _ = followSelection(of: model)
        state.load(shown, content: model.content(of: shown.id))
        state.title = "新标题"
        try days.passMidnight()
        model.moveSelection(by: -1)
        #expect(try days.store.item(id: shown.id)?.title == "新标题")
        #expect(model.selectedID == days.firstDay[100] && state.item?.id == model.selectedID)
        #expect(model.selectedItem?.id == model.selectedID)
    }

    /// 列表空了：预览的这条删掉了才关预览。只是搜索没有结果时不关。
    @Test func anEmptyListClosesThePreviewOnlyWhenItsClipIsGone() throws {
        let a = try insert("甲", at: 1)
        model.didShow()
        let closed = followSelection(of: model)
        let item = try #require(model.selectedItem)
        state.load(item, content: model.content(of: a))
        model.query = "没有这个"
        #expect(model.items.isEmpty && model.selectedID == nil)
        #expect(!closed.value && state.item?.id == a)
        model.query = ""
        #expect(model.selectedID == a && !closed.value)
        model.delete()
        #expect(closed.value)
    }

    /// 数据库读不出来时列表也是空的：不知道预览的这条还在不在，不当成删掉了，预览留着（Codex 第八轮审查）。
    @Test func aFailedReadDoesNotCloseThePreview() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PreviewSavingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("history.sqlite").path
        let store = try ClipStore(path: path)
        let a = try store.insert(ClipContent(kind: .text, text: "甲"), source: nil, at: Date(timeIntervalSince1970: 1))
        let model = HistoryModel(store: store)
        model.didShow()
        let closed = followSelection(of: model)
        state.load(try #require(model.selectedItem), content: model.content(of: a))
        // 从另一个连接把表改名，之后读都会失败。
        var other: OpaquePointer?
        try #require(sqlite3_open(path, &other) == SQLITE_OK)
        defer { sqlite3_close(other) }
        try #require(sqlite3_exec(other, "ALTER TABLE clips RENAME TO hidden", nil, nil, nil) == SQLITE_OK)
        model.reload()
        #expect(model.items.isEmpty && model.selectedID == nil)
        #expect(!closed.value && state.item?.id == a)
    }

    /// 右键预览没选中的甲，再右键删掉它：选中项没变，`onDelete` 告诉预览，换成选中的乙。
    /// 在 Pinboard 里只是把它拿掉，条目还在，预览不换。
    @Test func deletingThePreviewedCardThatIsNotSelectedIsReported() throws {
        let a = try insert("甲", at: 2)
        let b = try insert("乙", at: 1)
        let board = try store.createPinboard(name: "工作", color: .blue)
        try store.pin(a, to: board.id)
        model.didShow()
        model.moveSelection(by: 1)
        let card = try #require(model.items.first { $0.id == a })
        state.load(card, content: model.content(of: a))
        var deleted: [Int64] = [], selectionChanges = 0
        // 报的时候列表和选中项都已经改好了。
        model.onDelete = { [model] id in
            deleted.append(id)
            #expect(!model.items.contains { $0.id == id } && model.selectedID == b)
        }
        model.onSelectionChange = { selectionChanges += 1 }
        model.delete(card)
        #expect(deleted == [a] && selectionChanges == 0)
        guard case .show(let next, _) = state.follow(model.selectedItem, in: model) else {
            Issue.record("预览没有换成选中的卡片")
            return
        }
        #expect(next.id == b)

        model.undoDelete()
        model.showTab(board.id)
        model.delete(try #require(model.items.first { $0.id == a }))
        #expect(model.items.isEmpty && deleted == [a])
    }

    /// 搜索时预览里把甲改成乙的文字，再右键乙「在历史里查看」：选中乙时预览先保存，乙被合并掉。选中的是留下的甲，
    /// 不再改选被删掉的乙，不然回车、⌘⌫ 会作用到第一张丙上（Codex 第八轮审查的严重问题，0.3.1 就有）。
    /// `between` 是乙和甲之间隔了几条：甲在平常读的 200 条以外时也一样。
    @Test(arguments: [0, 198, 400])
    func showingAClipMergedAwayInHistorySelectsTheOneLeft(between: Int) throws {
        let a = try insert("筛选甲", at: 1)
        for index in 0..<between { _ = try insert("别的\(index)", at: 2) }
        let b = try insert("筛选乙", at: 3)
        let c = try insert("丙", at: 4)
        model.didShow()
        model.query = "筛选"
        model.moveSelection(by: 1)
        #expect(model.selectedID == a)
        _ = followSelection(of: model)
        try edit(a, to: "筛选乙")
        let card = try #require(model.items.first { $0.id == b })
        model.showInHistory(card)
        #expect(try store.item(id: b) == nil)
        #expect(model.query.isEmpty && model.items.first?.id == c)
        #expect(model.selectedID == a && model.selectedItem?.id == a)
        #expect(state.item?.id == a && model.jumpToSelectionCount == 1)
    }

    /// 编辑链接时把网址改成普通文字，正好和乙相同，再选中乙：合并后预览还停在这一条，类型从链接变成了文本。
    /// 正文编辑器还是原来那个，撤销记录留着（Codex 第八轮审查）。
    @Test func theEditorIsKeptWhenAnEditedLinkBecomesText() throws {
        let a = try store.insert(ClipContent(kind: .link, text: "https://example.com"), source: nil, at: Date(timeIntervalSince1970: 2))
        let b = try insert("乙", at: 1)
        model.didShow()
        // 真的预览窗口，但不显示出来。
        let controller = PreviewController(model: model)
        let state = controller.state, window = controller.window
        window.setContentSize(NSSize(width: 600, height: 300))
        model.onSelectionChange = { [model] in
            if case .show(let item, let content) = state.follow(model.selectedItem, in: model) { state.load(item, content: content) }
        }
        state.load(try #require(model.selectedItem), content: model.content(of: a), editing: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        window.contentView?.layoutSubtreeIfNeeded()
        let editor = try #require(state.textView)
        #expect(editor.string == "https://example.com" && editor.isEditable)
        editor.insertText("乙", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        #expect(state.bodyEdited && editor.undoManager?.canUndo == true)

        model.selectedID = b
        #expect(model.selectedID == a && state.item?.id == a && state.item?.kind == .text)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(state.textView === editor && editor.window === window && !window.isVisible)
        #expect(editor.string == "乙" && editor.undoManager?.canUndo == true)
    }

    /// 没有标题的甲改成有标题的乙的文字、标题没动：合并时甲用了乙的标题，保存时不再写空标题把它去掉（Codex 第七轮审查）。
    @Test func savingABodyThatMergesKeepsTheTitleItTookOver() throws {
        let a = try insert("甲", at: 2)
        let b = try insert("乙", title: "问候", at: 1)
        model.didShow()
        try edit(a, to: "乙")
        state.save(to: model)
        #expect(try store.item(id: b) == nil)
        #expect(try store.item(id: a)?.title == "问候")
    }

    /// 保存后预览还停在这一条（要换到的乙被合并进来了）：标题和字数换成保存后的，正文编辑器不重新载入，光标留在原处。
    /// 接着再改正文，合并来的标题还在；清空它也能去掉。
    @Test func theHeaderShowsTheSavedClipWhenThePreviewStaysOnIt() throws {
        let a = try insert("甲", at: 2)
        let b = try insert("乙的内容", title: "问候", at: 1)
        model.didShow()
        try edit(a, to: "乙的内容")
        let revision = state.revision
        _ = followSelection(of: model)
        model.selectedID = b
        #expect(state.item?.id == a && state.item?.textLength == 4 && state.content?.text == "乙的内容")
        #expect(state.title == "问候" && !state.titleEdited)
        #expect(state.revision == revision)

        textView.string = "再改一次"
        state.bodyEdited = true
        state.save(to: model)
        #expect(try store.item(id: a)?.title == "问候")
        state.title = ""
        state.save(to: model)
        #expect(try store.item(id: a)?.title == nil)
    }

    /// 改正文时标题也改了：合并后标题框里还是刚写的标题，不换成另一条的。
    @Test func theHeaderKeepsATitleTypedWithTheMergedText() throws {
        let a = try insert("甲", at: 2)
        let b = try insert("乙", title: "问候", at: 1)
        model.didShow()
        try edit(a, to: "乙")
        state.title = "新标题 "
        _ = followSelection(of: model)
        model.selectedID = b
        #expect(state.item?.id == a)
        #expect(state.title == "新标题 " && !state.titleEdited)
        #expect(try store.item(id: a)?.title == "新标题")
    }

    /// ⌘N 写下和有标题的乙相同的文字、没起标题：用的是乙这一条，它移到最前面、被选中，标题留着。
    @Test func newTextThatIsAlreadyThereKeepsItsTitle() throws {
        let b = try insert("乙", title: "问候", at: 1)
        let newer = try insert("甲", at: 2)
        model.didShow()
        #expect(model.items.map(\.id) == [newer, b])
        try edit(nil, to: "乙")
        state.save(to: model)
        #expect(model.items.map(\.id) == [b, newer] && model.selectedID == b)
        #expect(try store.item(id: b)?.title == "问候")
    }

    /// 标题真的清空了：照样去掉。
    @Test func clearingTheTitleStillRemovesIt() throws {
        let a = try insert("甲", title: "旧标题", at: 1)
        model.didShow()
        let item = try #require(model.items.first { $0.id == a })
        state.load(item, content: model.content(of: a))
        state.title = ""
        state.save(to: model)
        #expect(try store.item(id: a)?.title == nil)
    }
}
