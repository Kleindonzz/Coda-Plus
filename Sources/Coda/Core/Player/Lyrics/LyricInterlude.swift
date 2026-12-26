import Foundation

/// A stretch with no singing — the intro before the first line, or an
/// interlude between two lines whose end is actually known (word timing or
/// an authored duration). A line-timed LRC gap proves nothing: the line may
/// simply be sung slowly, so it never earns dots.
struct LyricInterlude: Equatable {
    /// When the previous line stops (0 for the intro).
    let start: TimeInterval
    /// When the next line starts.
    let end: TimeInterval
    /// The line the dots lead into.
    let nextIndex: Int

    var duration: TimeInterval { end - start }

    /// The dots count the listener in over the last stretch of the gap; a
    /// half-minute intro would otherwise light its first dot after ten
    /// seconds and read as broken.
    static let countdownWindow: TimeInterval = 9

    /// 0 before the countdown, 1 as the next line starts.
    func progress(at time: TimeInterval) -> Double {
        let window = min(duration, Self.countdownWindow)
        guard window > 0 else { return time >= end ? 1 : 0 }
        return min(1, max(0, (time - (end - window)) / window))
    }

    /// How lit one of the three dots is: they fill one after another.
    func dotFill(_ dot: Int, at time: TimeInterval) -> Double {
        min(1, max(0, progress(at: time) * 3 - Double(dot)))
    }
}

enum LyricInterludes {
    /// Shorter gaps are a breath between lines, not an interlude.
    static let minimumGap: TimeInterval = 4

    /// Interludes keyed by the index of the line they lead into.
    static func gaps(lines: [LyricLine], timeline: [TimedLyricLine]?) -> [Int: LyricInterlude] {
        guard let first = lines.first else { return [:] }
        var result: [Int: LyricInterlude] = [:]
        if first.time >= minimumGap {
            result[0] = LyricInterlude(start: 0, end: first.time, nextIndex: 0)
        }
        for index in lines.indices.dropFirst() {
            guard let previousEnd = end(of: index - 1, lines: lines, timeline: timeline) else { continue }
            let start = lines[index].time
            guard start - previousEnd >= minimumGap else { continue }
            result[index] = LyricInterlude(start: previousEnd, end: start, nextIndex: index)
        }
        return result
    }

    /// When a line stops being sung, when that is known: an authored
    /// duration, else its last timed word (background vocals included).
    private static func end(of index: Int, lines: [LyricLine],
                            timeline: [TimedLyricLine]?) -> TimeInterval? {
        if let timeline, timeline.indices.contains(index) {
            let line = timeline[index]
            var ends: [TimeInterval] = []
            if line.timingKind == .precise, let duration = line.duration, duration > 0 {
                ends.append(line.time + duration)
            }
            if let last = line.syllables.map(\.endTime).max() { ends.append(last) }
            if let background = line.backgroundVocal {
                if let duration = background.duration, duration > 0 {
                    ends.append(background.time + duration)
                }
                if let last = background.syllables.map(\.endTime).max() { ends.append(last) }
            }
            if let end = ends.max(), end > line.time { return end }
        }
        let line = lines[index]
        var ends: [TimeInterval] = []
        if let last = line.words?.map(\.end).max() { ends.append(last) }
        if let last = line.background?.words?.map(\.end).max() { ends.append(last) }
        guard let end = ends.max(), end > line.time else { return nil }
        return end
    }
}
