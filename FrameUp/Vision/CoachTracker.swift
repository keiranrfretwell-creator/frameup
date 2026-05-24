import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// Locks onto the subject of a `FramingSuggestion` at coach-mode entry and
/// follows it across video frames. The shot's crop rectangle is treated as
/// a *rigid* frame pinned to the subject:
/// - **Scale** comes from the camera's zoom factor (`currentZoom /
///   initialZoom`) — deterministic, jitter-free, and unaffected by
///   `VNTrackObjectRequest`'s noisy bounding-box dimensions. As the user
///   pinch-zooms, the spotlight grows in lockstep with the magnification.
/// - **Position** comes from the tracker's centroid so the spotlight pans
///   with the subject as the user re-aims.
///
/// Coordinates are top-left origin, normalized 0..1, to match the rest of
/// the pipeline. Vision uses bottom-left internally, so we flip Y at the
/// boundary.
final class CoachTracker {

    private(set) var isLocked: Bool = false

    private var sequenceHandler = VNSequenceRequestHandler()
    private var lastObservation: VNDetectedObjectObservation?
    private var initialAnchor: CGRect?
    private var initialCrop: CGRect?
    private var initialZoom: CGFloat?

    /// Confidence below which the tracker has effectively lost the
    /// subject. Kept low (0.1) because big zoom changes erode confidence
    /// even when the subject is still in frame; we'd rather keep guiding
    /// the user than blink the spotlight off mid-shot.
    private let confidenceFloor: Float = 0.10

    func lockOn(anchor: CGRect, crop: CGRect, zoom: CGFloat) {
        let bl = toBottomLeft(anchor)
        lastObservation = VNDetectedObjectObservation(boundingBox: bl)
        sequenceHandler = VNSequenceRequestHandler()
        initialAnchor = anchor
        initialCrop = crop
        initialZoom = zoom
        isLocked = true
    }

    func reset() {
        lastObservation = nil
        initialAnchor = nil
        initialCrop = nil
        initialZoom = nil
        isLocked = false
        sequenceHandler = VNSequenceRequestHandler()
    }

    struct TrackedFrame {
        let anchor: CGRect      // current subject rect, top-left normalized
        let crop: CGRect        // rigidly-transformed shot rect
        let confidence: Float
    }

    func track(pixelBuffer: CVPixelBuffer,
               orientation: CGImagePropertyOrientation,
               zoom: CGFloat) -> TrackedFrame? {
        guard let last = lastObservation,
              let initialAnchor,
              let initialCrop,
              let initialZoom else { return nil }

        let request = VNTrackObjectRequest(detectedObjectObservation: last)
        request.trackingLevel = .accurate

        do {
            try sequenceHandler.perform([request],
                                        on: pixelBuffer,
                                        orientation: orientation)
        } catch {
            return nil
        }

        guard let updated = request.results?.first as? VNDetectedObjectObservation else {
            return nil
        }
        guard updated.confidence >= confidenceFloor else {
            return nil
        }

        lastObservation = updated
        let newAnchor = toTopLeft(updated.boundingBox)
        let scale = zoom / max(initialZoom, 0.0001)
        let crop = rigidCrop(currentAnchorCenter: CGPoint(x: newAnchor.midX,
                                                          y: newAnchor.midY),
                             scale: scale,
                             initialAnchor: initialAnchor,
                             initialCrop: initialCrop)
        return TrackedFrame(anchor: newAnchor,
                            crop: crop,
                            confidence: updated.confidence)
    }

    /// Build a crop rect that scales by `scale` (driven by user zoom) and
    /// translates so the subject sits at the same fractional offset within
    /// the crop as it did at lock time.
    private func rigidCrop(currentAnchorCenter: CGPoint,
                           scale: CGFloat,
                           initialAnchor: CGRect,
                           initialCrop: CGRect) -> CGRect {
        let cropW = initialCrop.width * scale
        let cropH = initialCrop.height * scale

        let relX = (initialAnchor.midX - initialCrop.minX) / max(initialCrop.width, 1e-6)
        let relY = (initialAnchor.midY - initialCrop.minY) / max(initialCrop.height, 1e-6)

        return CGRect(
            x: currentAnchorCenter.x - relX * cropW,
            y: currentAnchorCenter.y - relY * cropH,
            width: cropW,
            height: cropH
        )
    }

    private func toBottomLeft(_ tl: CGRect) -> CGRect {
        CGRect(x: tl.minX,
               y: max(0, 1.0 - tl.maxY),
               width: tl.width,
               height: tl.height)
    }

    private func toTopLeft(_ bl: CGRect) -> CGRect {
        CGRect(x: bl.minX,
               y: max(0, 1.0 - bl.maxY),
               width: bl.width,
               height: bl.height)
    }
}
