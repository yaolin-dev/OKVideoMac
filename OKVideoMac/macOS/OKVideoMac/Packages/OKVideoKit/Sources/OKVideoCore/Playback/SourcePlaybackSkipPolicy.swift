import Foundation

/// Combines provider intervals with the user's per-line / per-episode rules.
/// Provider positions are milliseconds; all policy outputs are seconds.
public enum SourcePlaybackSkipPolicy {
    public static func allows(_ kind: PlaybackSkipSegment.Kind, line: PlaybackSkipRule?, episode: PlaybackSkipRule?) -> Bool {
        if kind == .middle { return true }
        let episodeField = kind == .opening ? episode?.opening : episode?.ending
        if let episodeField, episodeField.behavior != .inherit { return false }
        let lineField = kind == .opening ? line?.opening : line?.ending
        return lineField == nil || lineField?.behavior == .inherit
    }

    public static func startPosition(resume: TimeInterval?, providerMilliseconds: Double?,
                                     segments: [PlaybackSkipSegment], line: PlaybackSkipRule?,
                                     episode: PlaybackSkipRule?, canSeek: Bool) -> TimeInterval? {
        let manual = PlaybackSkipRuleResolver.resolve(line: line, episode: episode)
        let existing = PlaybackSkipPolicy.startPosition(resumePosition: resume, openingEnd: manual.openingEnd, canSeek: canSeek)
        guard canSeek else { return existing }
        let provider = providerMilliseconds.flatMap { $0.isFinite && $0 > 0 ? $0 / 1_000 : nil }
        let opening = allows(.opening, line: line, episode: episode)
            ? segments.filter { $0.kind == .opening && $0.startMilliseconds == 0 }.compactMap(\.end).max() : nil
        return [existing, provider, opening].compactMap { $0 }.max()
    }

    public static func activeSegment(at position: TimeInterval, segments: [PlaybackSkipSegment],
                                     line: PlaybackSkipRule?, episode: PlaybackSkipRule?,
                                     openingSuppressed: Bool, endingSuppressed: Bool) -> PlaybackSkipSegment? {
        segments.first {
            $0.contains(position) && allows($0.kind, line: line, episode: episode)
                && !($0.kind == .opening && openingSuppressed)
                && !($0.kind == .ending && endingSuppressed)
        }
    }
}
