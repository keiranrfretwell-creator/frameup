import CoreMedia
import CoreVideo
import Foundation
import Vision

final class SaliencyAnalyzer {

    /// Runs face / objectness / attention saliency / contour detection on
    /// the frame and asks OpportunityFinder to assemble compositional
    /// photo crops out of the results.
    func analyze(sampleBuffer: CMSampleBuffer) -> [FramingSuggestion] {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return []
        }

        // Working frame aspect (W:H) after the .right rotation Vision applies.
        let bufW = CVPixelBufferGetWidth(pixelBuffer)
        let bufH = CVPixelBufferGetHeight(pixelBuffer)
        let imageAspect = CGFloat(bufH) / CGFloat(bufW)

        let objectness = VNGenerateObjectnessBasedSaliencyImageRequest()
        let attention = VNGenerateAttentionBasedSaliencyImageRequest()
        let contours = VNDetectContoursRequest()
        contours.maximumImageDimension = 384
        contours.contrastAdjustment = 1.6
        contours.detectsDarkOnLight = true
        let faces = VNDetectFaceRectanglesRequest()

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer,
                                            orientation: .right,
                                            options: [:])
        do {
            try handler.perform([objectness, attention, contours, faces])
        } catch {
            return []
        }

        let attentionObs = attention.results?.first as? VNSaliencyImageObservation
        let objectnessSubjects = (objectness.results?.first as? VNSaliencyImageObservation)?
            .salientObjects ?? []
        let attentionSubjects = attentionObs?.salientObjects ?? []
        let faceObs = faces.results ?? []

        // Anchor priority: faces (always — boosted) → objectness (distinct
        // subjects) → attention (only if nothing else matched).
        var candidates: [(rect: CGRect, conf: Float)] = []
        candidates.append(contentsOf: faceObs.map {
            (Self.toTopLeft($0.boundingBox), min(1.0, $0.confidence * 1.5))
        })
        candidates.append(contentsOf: objectnessSubjects.map {
            (Self.toTopLeft($0.boundingBox), $0.confidence)
        })
        if candidates.isEmpty {
            candidates.append(contentsOf: attentionSubjects.map {
                (Self.toTopLeft($0.boundingBox), $0.confidence)
            })
        }
        guard !candidates.isEmpty else { return [] }

        let attentionRects = attentionSubjects.map { Self.toTopLeft($0.boundingBox) }

        // Heatmap from the attention pass — fine-grained per-pixel
        // saliency values for scoring.
        let heatmap: Heatmap?
        if let pb = attentionObs?.pixelBuffer {
            heatmap = Heatmap(pixelBuffer: pb)
        } else {
            heatmap = nil
        }

        let lines: [LineFeature]
        if let contoursObs = contours.results?.first as? VNContoursObservation {
            lines = LineExtractor.extract(from: contoursObs)
        } else {
            lines = []
        }

        return OpportunityFinder.findOpportunities(
            candidates: candidates,
            attentionRegions: attentionRects,
            heatmap: heatmap,
            lines: lines,
            imageAspect: imageAspect,
            maxResults: 6
        )
    }

    private static func toTopLeft(_ b: CGRect) -> CGRect {
        CGRect(x: b.minX, y: 1.0 - b.maxY, width: b.width, height: b.height)
    }
}
