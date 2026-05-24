import CoreGraphics
import Foundation

/// Generates and scores compositionally-meaningful crops — *photograph
/// frames*, not subject bounding boxes. Each output rectangle describes a
/// complete shot: a subject placed on a rule-of-thirds intersection with
/// breathing room and context, sized for one of several photo aspect
/// ratios. All rectangles are in normalized image coordinates with a
/// top-left origin (x,y in 0..1).
enum OpportunityFinder {

    private struct AspectOption {
        let label: String
        let ratio: CGFloat   // pixel W / H of the displayed photo
    }
    private static let aspectOptions: [AspectOption] = [
        AspectOption(label: "1:1",  ratio: 1.0),
        AspectOption(label: "4:5",  ratio: 4.0 / 5.0),
        AspectOption(label: "2:3",  ratio: 2.0 / 3.0),
        AspectOption(label: "5:4",  ratio: 5.0 / 4.0),
        AspectOption(label: "3:2",  ratio: 3.0 / 2.0),
        AspectOption(label: "16:9", ratio: 16.0 / 9.0)
    ]

    private static let coverageTargets: [CGFloat] = [0.45, 0.22, 0.13]
    private static let maxCropArea: CGFloat = 0.55

    private struct Placement {
        let label: String
        let x: CGFloat
        let y: CGFloat
    }
    /// Rule-of-thirds placements only — the subject lands on one of four
    /// power points. Centered compositions are deliberately excluded.
    private static let placements: [Placement] = [
        Placement(label: "NW", x: 1.0 / 3.0, y: 1.0 / 3.0),
        Placement(label: "NE", x: 2.0 / 3.0, y: 1.0 / 3.0),
        Placement(label: "SW", x: 1.0 / 3.0, y: 2.0 / 3.0),
        Placement(label: "SE", x: 2.0 / 3.0, y: 2.0 / 3.0)
    ]

    private static let maxAnchors = 3
    private static let defaultMaxResults = 3

    static func findOpportunities(
        candidates: [(rect: CGRect, conf: Float)],
        attentionRegions: [CGRect],
        heatmap: Heatmap? = nil,
        lines: [LineFeature] = [],
        imageAspect: CGFloat,
        maxResults: Int = defaultMaxResults
    ) -> [FramingSuggestion] {
        guard imageAspect > 0 else { return [] }

        // Filter anchors: skip degenerate / full-frame ones.
        let anchors = candidates
            .filter { $0.rect.width > 0.04 && $0.rect.height > 0.04 }
            .filter { $0.rect.width < 0.95 && $0.rect.height < 0.95 }
            .sorted { $0.conf > $1.conf }
            .prefix(maxAnchors)
        guard !anchors.isEmpty else { return [] }

        var allCrops: [ScoredCrop] = []
        for anchor in anchors {
            for aspect in aspectOptions {
                for coverage in coverageTargets {
                    for placement in placements {
                        guard let rect = makeCrop(
                            anchor: anchor.rect,
                            targetPixelAspect: aspect.ratio,
                            targetCoverage: coverage,
                            placement: placement,
                            imageAspect: imageAspect
                        ) else { continue }

                        let s = score(
                            crop: rect,
                            anchor: anchor.rect,
                            anchorConfidence: anchor.conf,
                            placement: placement,
                            attention: attentionRegions,
                            heatmap: heatmap,
                            lines: lines,
                            imageAspect: imageAspect
                        )
                        guard s > 0 else { continue }

                        allCrops.append(ScoredCrop(
                            rect: rect,
                            score: s,
                            anchor: anchor.rect,
                            aspectRatio: aspect.ratio,
                            placement: placement
                        ))
                    }
                }
            }
        }
        guard !allCrops.isEmpty else { return [] }

        return selectDiverse(allCrops, maxResults: maxResults)
            .map { sc in
                FramingSuggestion(rect: sc.rect, score: sc.score, anchor: sc.anchor)
            }
    }

    // MARK: - Candidate generation

    private static func makeCrop(
        anchor: CGRect,
        targetPixelAspect: CGFloat,
        targetCoverage: CGFloat,
        placement: Placement,
        imageAspect: CGFloat
    ) -> CGRect? {
        // Convert pixel-aspect to normalized aspect:
        //   pixelW/pixelH = (cropW_n × imgW) / (cropH_n × imgH)
        //   → cropW_n / cropH_n = targetPixelAspect / imageAspect
        let normRatio = targetPixelAspect / imageAspect

        let anchorAreaN = anchor.width * anchor.height
        let targetAreaN = anchorAreaN / max(targetCoverage, 0.001)

        var cropH = sqrt(targetAreaN / max(normRatio, 0.0001))
        var cropW = cropH * normRatio

        let minW = anchor.width * 1.05
        let minH = anchor.height * 1.05
        if cropW < minW {
            cropW = minW
            cropH = cropW / max(normRatio, 0.0001)
        }
        if cropH < minH {
            cropH = minH
            cropW = cropH * normRatio
        }

        if cropW > 1.0 {
            cropW = 1.0
            cropH = cropW / max(normRatio, 0.0001)
        }
        if cropH > 1.0 {
            cropH = 1.0
            cropW = cropH * normRatio
        }
        if cropW < 0.12 || cropH < 0.12 { return nil }
        if cropW > 1.0 || cropH > 1.0 { return nil }
        if cropW * cropH > maxCropArea { return nil }

        let anchorCenter = CGPoint(x: anchor.midX, y: anchor.midY)
        var ox = anchorCenter.x - cropW * placement.x
        var oy = anchorCenter.y - cropH * placement.y
        ox = max(0, min(1.0 - cropW, ox))
        oy = max(0, min(1.0 - cropH, oy))

        return CGRect(x: ox, y: oy, width: cropW, height: cropH)
    }

    // MARK: - Scoring

    private static func score(
        crop: CGRect,
        anchor: CGRect,
        anchorConfidence: Float,
        placement: Placement,
        attention: [CGRect],
        heatmap: Heatmap?,
        lines: [LineFeature],
        imageAspect: CGFloat
    ) -> Float {
        let intersect = crop.intersection(anchor)
        guard !intersect.isNull, !intersect.isEmpty else { return 0 }
        let containedFrac = (intersect.width * intersect.height)
            / max(anchor.width * anchor.height, 0.0001)
        guard containedFrac > 0.85 else { return 0 }

        // Composition: anchor's actual center close to placement target.
        let cx = (anchor.midX - crop.minX) / crop.width
        let cy = (anchor.midY - crop.minY) / crop.height
        let placementError = hypot(cx - placement.x, cy - placement.y)
        let placementScore = max(0.0, 1.0 - placementError * 2.5)

        // Coverage sweet spot: peaks 22–45%, drops outside 10–50%.
        let actualCoverage = (anchor.width * anchor.height) / (crop.width * crop.height)
        let coverageScore: CGFloat
        if actualCoverage < 0.04 || actualCoverage > 0.75 {
            coverageScore = 0.1
        } else if actualCoverage < 0.10 {
            coverageScore = (actualCoverage - 0.04) / 0.06 * 0.6 + 0.3
        } else if actualCoverage > 0.50 {
            coverageScore = max(0.2, 1.0 - (actualCoverage - 0.50) / 0.25)
        } else {
            coverageScore = 1.0
        }

        // Breathing room: anchor not kissing the crop edges.
        let topGap = anchor.minY - crop.minY
        let bottomGap = crop.maxY - anchor.maxY
        let leftGap = anchor.minX - crop.minX
        let rightGap = crop.maxX - anchor.maxX
        let minGap = min(topGap, bottomGap, leftGap, rightGap)
        let gapScore: CGFloat
        if minGap < 0.015      { gapScore = 0.2 }
        else if minGap < 0.04  { gapScore = 0.6 }
        else                   { gapScore = 1.0 }

        // Attention bbox inclusion (small signal — heatmap is the main one).
        let attentionScore: CGFloat
        if attention.isEmpty {
            attentionScore = 0.5
        } else {
            let totalIn = attention.reduce(CGFloat(0)) { acc, r in
                let i = crop.intersection(r)
                return (i.isNull || i.isEmpty) ? acc : acc + i.width * i.height
            }
            let totalAtt = attention.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
            attentionScore = totalAtt > 0 ? min(1.0, totalIn / totalAtt) : 0.5
        }

        // Heatmap-based attention concentration. A "good" crop holds
        // disproportionately more of the visual weight than its area
        // share — i.e., it captures the interesting stuff and excludes
        // the boring stuff.
        let heatmapScore: CGFloat
        if let h = heatmap, h.total > 0 {
            let cropSum = h.sum(in: crop)
            let containment = CGFloat(cropSum / h.total)
            let cropArea = crop.width * crop.height
            // Efficiency = containment / area share. 1.0 = average density,
            // > 1.0 = denser-than-average attention inside the crop.
            let efficiency = containment / max(cropArea, 0.001)
            heatmapScore = max(0, min(1.0, (efficiency - 0.8) / 1.0))
        } else {
            heatmapScore = 0.5
        }

        // Orientation match: tall subject → portrait crop, wide → landscape.
        let subjectPxAspect = (anchor.width / max(anchor.height, 0.0001)) * imageAspect
        let cropPxAspect = (crop.width / max(crop.height, 0.0001)) * imageAspect
        let orientationMatch: Float =
            (orientationCategory(subjectPxAspect) == orientationCategory(cropPxAspect))
            ? 1.0 : 0.7

        let composite = Float(
            placementScore * 0.30 +
            coverageScore  * 0.15 +
            gapScore       * 0.10 +
            attentionScore * 0.10 +
            heatmapScore   * 0.35
        )

        // Leading-line bonus: up to +30% for crops with strong contour
        // lines that enter the frame and point toward the subject.
        let leading = leadingLineScore(crop: crop, anchor: anchor, lines: lines)
        let leadingMultiplier: Float = 1.0 + 0.30 * leading

        return anchorConfidence * composite * orientationMatch * leadingMultiplier
    }

    private static func leadingLineScore(crop: CGRect,
                                         anchor: CGRect,
                                         lines: [LineFeature]) -> Float {
        guard !lines.isEmpty else { return 0 }
        let anchorCenter = CGPoint(x: anchor.midX, y: anchor.midY)
        var best: Float = 0

        for line in lines {
            let intersection = crop.intersection(line.bounds)
            guard !intersection.isNull, !intersection.isEmpty else { continue }

            let lineArea = max(line.bounds.width * line.bounds.height, 1e-6)
            let visibleFrac = (intersection.width * intersection.height) / lineArea
            guard visibleFrac > 0.40 else { continue }

            let cd = hypot(line.centroid.x - anchorCenter.x,
                           line.centroid.y - anchorCenter.y)
            guard cd > 0.08 else { continue }

            let toSubX = (anchorCenter.x - line.centroid.x) / cd
            let toSubY = (anchorCenter.y - line.centroid.y) / cd
            let cos = abs(line.direction.dx * toSubX + line.direction.dy * toSubY)
            let alignment = Float(cos)

            let touchesH = line.bounds.minX <= crop.minX + 0.04 ||
                           line.bounds.maxX >= crop.maxX - 0.04
            let touchesV = line.bounds.minY <= crop.minY + 0.04 ||
                           line.bounds.maxY >= crop.maxY - 0.04
            let edgeBonus: Float = (touchesH || touchesV) ? 1.4 : 1.0

            let s = alignment * line.strength * edgeBonus
            if s > best { best = s }
        }
        return min(1.0, best)
    }

    private static func orientationCategory(_ aspect: CGFloat) -> Int {
        if aspect < 0.95 { return -1 }
        if aspect > 1.05 { return 1 }
        return 0
    }

    // MARK: - Diversity-aware selection

    private struct ScoredCrop {
        let rect: CGRect
        let score: Float
        let anchor: CGRect
        let aspectRatio: CGFloat
        let placement: Placement
    }

    /// Iterative greedy selection: pick the top score, then for each
    /// subsequent slot pick the candidate whose `score × (1 - penalty)` is
    /// highest, where penalty grows with overlap, same-aspect-orientation,
    /// same-anchor, and same-placement compared to already-picked crops.
    /// This forces visually distinct compositions instead of three
    /// near-identical framings of the same subject.
    private static func selectDiverse(_ crops: [ScoredCrop],
                                      maxResults: Int) -> [ScoredCrop] {
        guard !crops.isEmpty else { return [] }
        var pool = crops.sorted { $0.score > $1.score }
        var picked: [ScoredCrop] = [pool.removeFirst()]

        while picked.count < maxResults && !pool.isEmpty {
            var bestIdx: Int?
            var bestAdjusted: Float = -.infinity

            for (i, c) in pool.enumerated() {
                let pen = diversityPenalty(c, against: picked)
                if pen >= 0.95 { continue }
                let adjusted = c.score * (1.0 - pen)
                if adjusted > bestAdjusted {
                    bestAdjusted = adjusted
                    bestIdx = i
                }
            }
            if let i = bestIdx {
                picked.append(pool.remove(at: i))
            } else {
                break
            }
        }
        return picked
    }

    private static func diversityPenalty(_ c: ScoredCrop,
                                         against picked: [ScoredCrop]) -> Float {
        var maxPenalty: Float = 0
        for p in picked {
            let overlap = iou(c.rect, p.rect)
            if overlap > 0.50 { return 1.0 }   // hard reject — same shot

            var pen: Float = 0
            pen += Float(overlap) * 0.40

            // Same orientation category (both portrait, or both landscape)
            if orientationCategory(c.aspectRatio) == orientationCategory(p.aspectRatio) {
                pen += 0.10
            }

            // Same anchor — different subjects produce more visually
            // distinct shots when available.
            if c.anchor == p.anchor {
                pen += 0.20
            }

            // Same / adjacent placement — diagonal pairings (NW+SE,
            // NE+SW) produce the most differentiated compositions.
            let pDist = hypot(c.placement.x - p.placement.x,
                              c.placement.y - p.placement.y)
            if pDist < 0.05      { pen += 0.15 }
            else if pDist < 0.30 { pen += 0.05 }

            maxPenalty = max(maxPenalty, pen)
        }
        return min(0.95, maxPenalty)
    }

    private static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull, !i.isEmpty else { return 0 }
        let inter = i.width * i.height
        let union = a.width * a.height + b.width * b.height - inter
        return union > 0 ? inter / union : 0
    }
}
