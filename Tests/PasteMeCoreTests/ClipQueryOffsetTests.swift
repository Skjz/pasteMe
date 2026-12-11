import Foundation
import Testing
@testable import PasteMeCore

/// ⌘→ 只读结果末尾的一段（#90）：带 `offset` 的查询先取这一段的 id 再读内容，顺序和条数要和一次读出来的一样。
@Suite struct ClipQueryOffsetTests {
    let store: ClipStore

    init() throws {
        store = try ClipStore(path: ":memory:")
        for index in 0..<60 {
            let text = (index % 2 == 0 ? "even" : "odd") + " \(index)"
            // 每三条同一个时间，看同时间时按 id 排得对不对。
            try store.insert(ClipContent(kind: .text, text: text), source: nil, at: Date(timeIntervalSince1970: Double(index / 3)))
        }
        let ids = try store.items(matching: ClipQuery(limit: 100)).map(\.id)
        try store.setPinnedToTop(true, id: ids[40], at: Date(timeIntervalSince1970: 1_000))
        try store.setPinnedToTop(true, id: ids[50], at: Date(timeIntervalSince1970: 2_000))
    }

    @Test func aSliceMatchesTheSameRowsReadAllAtOnce() throws {
        for text in ["", "even"] {
            var all = ClipQuery(text: text, limit: 100)
            let everything = try store.items(matching: all).map(\.id)
            #expect(try store.count(matching: all) == everything.count)
            for (offset, limit) in [(0, 10), (7, 5), (25, 100), (everything.count - 3, 10)] {
                all.offset = offset
                all.limit = limit
                let slice = try store.items(matching: all).map(\.id)
                #expect(slice == Array(everything.dropFirst(offset).prefix(limit)), "\(text) \(offset) \(limit)")
            }
        }
    }
}
