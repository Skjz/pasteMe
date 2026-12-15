import AppKit
import Foundation
import Testing
@testable import PasteMeApp
import PasteMeCore

/// 预览保存修改（#10）：先记下预览的是哪一条再保存，保存时合并掉的、标题改过的条目重新读（Codex 第六、七轮审查）。
/// 不开窗口，直接用 `PreviewState`，正文放在一个不上屏的 `NSTextView` 里。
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

    /// 搜索「筛选」时预览里把甲改成乙的文字，再右键乙「编辑…」：保存时甲乙合并、乙被删掉，改过的甲不再符合搜索，
    /// 面板改选了丙，预览跟着换到丙。要打开的是保存前预览的甲，不是丙（Codex 第六轮审查的严重问题）。
    @Test func openingAClipMergedAwayWhileSearchingOpensTheOneThatWasShown() throws {
        let a = try insert("筛选甲", title: "保留", at: 3)
        let b = try insert("乙", title: "筛选乙", at: 2)
        let c = try insert("筛选丙", at: 1)
        model.didShow()
        model.query = "筛选"
        // 面板改选时预览跟着换，`PreviewController.follow` 做的事。
        model.onSelectionChange = { [model, state] in
            if let item = model.selectedItem, item.id != state.item?.id {
                state.load(item, content: model.content(of: item.id))
            }
        }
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
        try edit(a, to: "乙")
        let card = try #require(model.items.first { $0.id == b })
        model.selectedID = b
        #expect(state.clipToFollow(card, in: model) == nil)
        #expect(model.selectedID == a)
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
        let card = try #require(model.items.first { $0.id == b })
        model.selectedID = b
        #expect(state.clipToFollow(card, in: model) == nil)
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
        let card = try #require(model.items.first { $0.id == b })
        model.selectedID = b
        #expect(state.clipToFollow(card, in: model) == nil)
        #expect(state.title == "新标题 " && !state.titleEdited)
        #expect(try store.item(id: a)?.title == "新标题")
    }

    /// ⌘N 写下和有标题的乙相同的文字、没起标题：用的是乙这一条，它的标题留着。
    @Test func newTextThatIsAlreadyThereKeepsItsTitle() throws {
        let b = try insert("乙", title: "问候", at: 1)
        model.didShow()
        try edit(nil, to: "乙")
        state.save(to: model)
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
