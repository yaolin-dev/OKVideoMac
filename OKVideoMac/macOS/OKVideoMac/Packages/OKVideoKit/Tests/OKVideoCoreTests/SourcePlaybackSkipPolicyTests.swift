import XCTest
@testable import OKVideoCore

final class SourcePlaybackSkipPolicyTests: XCTestCase {
    private let identity = PlaybackSkipRuleIdentity(configurationID: UUID(), siteKey: "fixture", contentID: "video", lineID: "line")
    private var segments: [PlaybackSkipSegment] {
        [.init(kind: .opening, startMilliseconds: 0, endMilliseconds: 90_000)!,
         .init(kind: .middle, startMilliseconds: 120_000, endMilliseconds: 130_000)!,
         .init(kind: .ending, startMilliseconds: 900_000, endMilliseconds: nil)!]
    }

    func testStartUsesMaximumOfResumeProviderMillisecondsAndOpening() {
        XCTAssertEqual(start(resume: 10, provider: 42_500), 90)
        XCTAssertEqual(start(resume: 100, provider: 42_500), 100)
        XCTAssertEqual(start(resume: 100, provider: 120_500), 120.5)
        XCTAssertEqual(start(resume: nil, provider: nil), 90)
    }

    func testManualOverrideAndDisabledOpeningSuppressOnlySourceOpening() {
        let manual = PlaybackSkipRule(identity: identity, opening: .enabled(30))
        XCTAssertEqual(start(resume: nil, provider: nil, line: manual), 30)
        XCTAssertEqual(start(resume: nil, provider: 45_000, line: manual), 45)
        let disabled = PlaybackSkipRule(identity: identity, opening: .disabled)
        XCTAssertNil(start(resume: nil, provider: nil, line: disabled))
        XCTAssertNil(start(resume: nil, provider: nil, episode: disabled))
        XCTAssertEqual(start(resume: nil, provider: nil, line: disabled,
                             episode: PlaybackSkipRule(identity: identity, opening: .enabled(20))), 20)
    }

    func testInheritedEpisodeHonorsExplicitLineSetting() {
        let line = PlaybackSkipRule(identity: identity, opening: .disabled, ending: .disabled)
        let episode = PlaybackSkipRule(identity: identity)
        XCTAssertFalse(SourcePlaybackSkipPolicy.allows(.opening, line: line, episode: episode))
        XCTAssertFalse(SourcePlaybackSkipPolicy.allows(.ending, line: line, episode: episode))
        XCTAssertTrue(SourcePlaybackSkipPolicy.allows(.middle, line: line, episode: episode))
    }

    func testNonSeekableMediaDoesNotApplyProviderStartOrSourceSkip() {
        XCTAssertEqual(start(resume: 20, provider: 120_000, canSeek: false), 20)
        XCTAssertNil(start(resume: nil, provider: 120_000, canSeek: false))
    }

    func testManualRewindSuppressesOpeningAndEndingButNotMiddle() {
        func active(_ position: Double) -> PlaybackSkipSegment? {
            SourcePlaybackSkipPolicy.activeSegment(at: position, segments: segments, line: nil, episode: nil,
                openingSuppressed: true, endingSuppressed: true)
        }
        XCTAssertNil(active(10))
        XCTAssertEqual(active(120)?.end, 130)
        XCTAssertNil(active(130))
        XCTAssertNil(active(950))
        XCTAssertNil(active(.nan))
    }

    func testSegmentsKeepProviderOrderAndEndingCanBeUnbounded() {
        let active = SourcePlaybackSkipPolicy.activeSegment(at: 900, segments: segments, line: nil, episode: nil,
            openingSuppressed: false, endingSuppressed: false)
        XCTAssertEqual(active?.kind, .ending)
        XCTAssertNil(active?.end)
        let overlapping = PlaybackSkipSegment(kind: .middle, startMilliseconds: 10_000, endMilliseconds: 20_000)!
        XCTAssertEqual(SourcePlaybackSkipPolicy.activeSegment(at: 15, segments: [overlapping] + segments,
            line: nil, episode: nil, openingSuppressed: false, endingSuppressed: false), overlapping)
    }

    func testInvalidProviderPositionsCannotCorruptResume() {
        let disabled = PlaybackSkipRule(identity: identity, opening: .disabled)
        for value in [Double.nan, .infinity, -.infinity, -1] {
            XCTAssertEqual(start(resume: 10, provider: value, line: disabled), 10)
        }
    }

    func testTrackMetadataDecodesOldSnapshotsAndRoundTripsNewFlags() throws {
        let old = try JSONDecoder().decode(MediaTrack.self, from: Data(#"{"id":1,"type":"subtitle","title":"English","isSelected":false}"#.utf8))
        XCTAssertNil(old.isForced)
        XCTAssertNil(old.isDefault)
        var new = old
        new.isForced = true
        new.isDefault = false
        XCTAssertEqual(try JSONDecoder().decode(MediaTrack.self, from: JSONEncoder().encode(new)), new)
    }

    private func start(resume: Double?, provider: Double?, line: PlaybackSkipRule? = nil,
                       episode: PlaybackSkipRule? = nil, canSeek: Bool = true) -> Double? {
        SourcePlaybackSkipPolicy.startPosition(resume: resume, providerMilliseconds: provider,
            segments: segments, line: line, episode: episode, canSeek: canSeek)
    }
}
