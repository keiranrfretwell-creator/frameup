import CoreGraphics
import Foundation

/// Persists a small set of `FramingSuggestion`s across analysis frames so
/// the boxes don't flicker as the user holds the phone steady. Each frame:
/// match each tracked suggestion to the best fresh candidate by IoU,
/// applying a size-similarity guard so suggestions can't slowly inflate
/// into the entire frame; smooth-lerp position; evict on consecutive
/// misses or scene change.
final class SuggestionTracker {

    private(set) var tracked: [FramingSuggestion] = []
    private var missCounts: [UUID: Int] = [:]
    private var consecutiveAllMissCount = 0

    private let capacity: Int

    /// Per-frame interpolation weight toward matched candidate.
    private let smoothing: CGFloat = 0.30

    /// Minimum IoU to accept a match. Higher = stickier identity, less
    /// drift; too high and tracked boxes lose their match easily.
    private let matchIoUThreshold: CGFloat = 0.40

    /// Candidate area must fall within this multiplicative range of the
    /// tracked rect's area to be considered the same shot. Stops boxes
    /// from gradually inflating when a borderline-larger crop matches.
    private let sizeSimilarityMin: CGFloat = 0.55
    private let sizeSimilarityMax: CGFloat = 1.80

    /// Consecutive misses before a single tracked suggestion is dropped.
    private let missThreshold: Int = 2

    /// Consecutive frames where ZERO tracked items match → scene changed,
    /// reset everything and refill from fresh candidates.
    private let sceneChangeFrames: Int = 2

    /// Don't fill an empty slot with a candidate that overlaps an existing
    /// tracked suggestion above this IoU.
    private let crowdingIoU: CGFloat = 0.40

    /// Defensive: reject candidates that are too large to feel like a
    /// "shot." OpportunityFinder already caps crop area, but this is a
    /// belt-and-braces guard.
    private let maxCandidateArea: CGFloat = 0.65

    init(capacity: Int = 2) {
        self.capacity = capacity
    }

    func update(with rawCandidates: [FramingSuggestion]) {
        let candidates = rawCandidates.filter {
            $0.rect.width * $0.rect.height <= maxCandidateArea
        }

        // No usable candidates this frame.
        guard !candidates.isEmpty else {
            consecutiveAllMissCount += 1
            tracked = tracked.compactMap { s in
                let next = (missCounts[s.id] ?? 0) + 1
                if next >= missThreshold {
                    missCounts.removeValue(forKey: s.id)
                    return nil
                }
                missCounts[s.id] = next
                return s
            }
            if consecutiveAllMissCount >= sceneChangeFrames {
                hardReset()
            }
            return
        }

        var available = candidates
        var nextTracked: [FramingSuggestion] = []
        var matchedCount = 0

        for s in tracked {
            let trackedArea = s.rect.width * s.rect.height

            var bestIdx: Int?
            var bestIoU: CGFloat = 0
            for (i, c) in available.enumerated() {
                let candArea = c.rect.width * c.rect.height
                let sizeRatio = candArea / max(trackedArea, 1e-6)
                if sizeRatio < sizeSimilarityMin || sizeRatio > sizeSimilarityMax {
                    continue
                }
                let iouVal = iou(s.rect, c.rect)
                if iouVal > bestIoU {
                    bestIoU = iouVal
                    bestIdx = i
                }
            }

            if let idx = bestIdx, bestIoU >= matchIoUThreshold {
                let cand = available[idx]
                let smoothed = lerp(s.rect, toward: cand.rect, t: smoothing)
                nextTracked.append(FramingSuggestion(
                    id: s.id, rect: smoothed, score: cand.score
                ))
                missCounts[s.id] = 0
                available.remove(at: idx)
                matchedCount += 1
            } else {
                let next = (missCounts[s.id] ?? 0) + 1
                if next >= missThreshold {
                    missCounts.removeValue(forKey: s.id)
                } else {
                    missCounts[s.id] = next
                    nextTracked.append(s)
                }
            }
        }

        // Scene-change: every tracked suggestion failed to match.
        if !tracked.isEmpty && matchedCount == 0 {
            consecutiveAllMissCount += 1
        } else {
            consecutiveAllMissCount = 0
        }

        if consecutiveAllMissCount >= sceneChangeFrames {
            for s in nextTracked { missCounts.removeValue(forKey: s.id) }
            nextTracked.removeAll()
            available = candidates   // restore for fill
            consecutiveAllMissCount = 0
        }

        // Fill open slots with highest-scoring unused candidates.
        let pool = available.sorted { $0.score > $1.score }
        for c in pool {
            if nextTracked.count >= capacity { break }
            let crowded = nextTracked.contains { iou($0.rect, c.rect) > crowdingIoU }
            if !crowded {
                nextTracked.append(c)
                missCounts[c.id] = 0
            }
        }

        tracked = nextTracked
    }

    func reset() { hardReset() }

    private func hardReset() {
        tracked.removeAll()
        missCounts.removeAll()
        consecutiveAllMissCount = 0
    }

    private func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull, !i.isEmpty else { return 0 }
        let inter = i.width * i.height
        let union = a.width * a.height + b.width * b.height - inter
        return union > 0 ? inter / union : 0
    }

    private func lerp(_ a: CGRect, toward b: CGRect, t: CGFloat) -> CGRect {
        CGRect(
            x: a.minX + (b.minX - a.minX) * t,
            y: a.minY + (b.minY - a.minY) * t,
            width: a.width + (b.width - a.width) * t,
            height: a.height + (b.height - a.height) * t
        )
    }
}
