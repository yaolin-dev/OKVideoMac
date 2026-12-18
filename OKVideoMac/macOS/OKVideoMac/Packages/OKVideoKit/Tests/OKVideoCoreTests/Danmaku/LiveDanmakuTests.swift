import Foundation
import XCTest
@testable import OKVideoCore

final class LiveDanmakuTests: XCTestCase {
    func testReferencePreservesDecodedAuthorityAndSingleEncodedSegment() throws {
        for value in ["spider://Case_Key/a%2Fb%3F中文", "SPIDER://Case_Key//a%2Fb%3F中文//"] {
            let reference = try XCTUnwrap(LiveDanmakuReference(value))
            XCTAssertEqual(reference.siteKey, "Case_Key")
            XCTAssertEqual(reference.id, "a/b?中文")
            XCTAssertEqual(LiveDanmakuReference(reference.url), reference)
        }
        for value in ["https://key/id", "spider:///id", "spider://key/", "spider://key/a/b", "spider://key/id?", "spider://key/id#"] {
            XCTAssertNil(LiveDanmakuReference(URL(string: value)!), value)
        }
    }
    func testNormalizerKeepsLiveReferenceButDoesNotAcceptMalformedOnes() throws {
        let values = DanmakuSourceNormalizer.sources(from: .array([.string("spider://Key/a%2Fb中文"), .string("spider://key/a/b")]),
            provider: "fixture", runtimeGeneration: 4)
        XCTAssertEqual(values.count, 1)
        XCTAssertEqual(values.first.flatMap { LiveDanmakuReference($0.runtime.url) }?.id, "a/b中文")
        XCTAssertEqual(values.first?.runtime.runtimeGeneration, 4)
    }
    func testCommentsAndStatusFollowFongMiLimits() throws {
        guard case .comment(let normal) = try LiveDanmakuEvent.parse(.object(["text": .string("hello")]), id: "one") else { return XCTFail() }
        XCTAssertEqual(normal.mode, .scrolling); XCTAssertEqual(normal.fontSize, 25); XCTAssertEqual(normal.color, 0xffffff)
        guard case .comment(let reverse) = try LiveDanmakuEvent.parse(.object(["text": .string("反向"), "type": .integer(6), "size": .number(96), "colors": .array([.integer(0xff0000), .integer(0x00ff00)])])) else { return XCTFail() }
        XCTAssertEqual(reverse.mode, .reverse); XCTAssertEqual(reverse.gradientColors, [0xff0000, 0x00ff00])
        for state in ["ready", "retrying", "error"] {
            XCTAssertEqual(try LiveDanmakuEvent.parse(.object(["state": .string(state), "msg": .string("状态")])), .state(LiveDanmakuEvent.State(rawValue: state)!, message: "状态"))
        }
        let invalid: [JSONValue] = [.array([]), .object([:]), .object(["text": .string(" ")]),
            .object(["text": .string(String(repeating: "a", count: 4097))]),
            .object(["text": .string("a"), "type": .integer(7)]),
            .object(["text": .string("a"), "type": .number(1.5)]),
            .object(["text": .string("a"), "color": .bool(true)]),
            .object(["text": .string("a"), "color": .integer(0x1000000)]),
            .object(["text": .string("a"), "size": .number(.infinity)]),
            .object(["text": .string("a"), "colors": .array([.integer(1)])]),
            .object(["state": .string("unknown")]), .object(["state": .string("ready"), "text": .string("a")]),
            .object(["state": .string("ready"), "msg": .integer(1)]),
            .object(["state": .string("ready"), "msg": .string(String(repeating: "a", count: 513))])]
        for event in invalid { XCTAssertThrowsError(try LiveDanmakuEvent.parse(event)) }
    }
    func testOldCommentCacheDecodesWithoutGradientAndReverseRoundTrips() throws {
        let data = Data(#"{"id":"old","time":1,"mode":1,"fontSize":25,"color":16777215,"text":"old"}"#.utf8)
        let old = try JSONDecoder().decode(DanmakuComment.self, from: data)
        XCTAssertNil(old.gradientColors)
        guard case .comment(let value) = try LiveDanmakuEvent.parse(.object(["text": .string("new"), "type": .integer(6), "colors": .array([.integer(0), .integer(1)])])) else { return XCTFail() }
        XCTAssertEqual(try JSONDecoder().decode(DanmakuComment.self, from: JSONEncoder().encode(value)), value)
    }

    func testLongRunningTimelineIsBoundedAndExpiresOldMessages() {
        var buffer = LiveDanmakuTimelineBuffer()
        for i in 0..<600 { buffer.append(comment("\(i)"), at: 1) }
        XCTAssertEqual(buffer.count, 512)
        XCTAssertEqual(Set(buffer.timeline.comments.map(\.id)), Set((88..<600).map(String.init)))
        buffer.append(comment("new"), at: 30)
        XCTAssertEqual(buffer.timeline.comments.map(\.id), ["new"])
        buffer.append(comment("seek"), at: 2)
        XCTAssertEqual(buffer.timeline.comments.map(\.id), ["seek"])
        buffer.append(comment("invalid"), at: .nan)
        XCTAssertEqual(buffer.count, 1)
    }

    func testTextByteBudgetAlsoBoundsLargeUnicodeComments() {
        var buffer = LiveDanmakuTimelineBuffer()
        let text = String(repeating: "中文", count: 2048)
        for i in 0..<400 { var item = comment("\(i)"); item.text = text; buffer.append(item, at: 4) }
        XCTAssertLessThanOrEqual(buffer.textBytes, LiveDanmakuTimelineBuffer.maximumTextBytes)
        XCTAssertEqual(buffer.count, LiveDanmakuTimelineBuffer.maximumTextBytes / text.utf8.count)
        buffer.reset(); XCTAssertEqual(buffer.count, 0); XCTAssertEqual(buffer.textBytes, 0)
    }

    func testOpposingLaneExclusionDoesNotConsumeTheBlockedLane() {
        var scheduler = DanmakuLaneScheduler(laneCount: 2)
        XCTAssertEqual(scheduler.reserve(at: 1, textWidth: 100, viewportWidth: 500, lifetime: 6,
                                         excludingLanes: [0])?.lane, 1)
        XCTAssertNil(scheduler.reserve(at: 1, textWidth: 100, viewportWidth: 500, lifetime: 6, excludingLanes: [0, 1]))
        XCTAssertEqual(scheduler.reserve(at: 1, textWidth: 100, viewportWidth: 500, lifetime: 6)?.lane, 0)
    }

    func testSubscriptionClosesExactlyOnceAcrossConcurrentCancellationAndDeinit() {
        final class Count: @unchecked Sendable {
            let lock = NSLock(); var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
        }
        let count = Count()
        var subscription: LiveDanmakuSubscription? = .init(events: .init { $0.finish() }, cancel: { count.increment() })
        do {
            let owned = subscription!
            DispatchQueue.concurrentPerform(iterations: 20) { _ in owned.close() }
        }
        subscription = nil
        XCTAssertEqual(count.value, 1)
    }

    private func comment(_ id: String) -> DanmakuComment {
        .init(id: id, time: 9999, mode: .scrolling, fontSize: 25, color: 0xffffff, text: id)
    }
}
