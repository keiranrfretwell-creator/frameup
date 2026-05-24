import CoreGraphics
import Foundation
import Vision

/// A linear feature extracted from a Vision contour observation. It
/// summarises a contour by its centroid, principal axis (direction), and
/// "lineness" — useful for reasoning about leading lines without dealing
/// with the contour's full point list at scoring time.
///
/// All fields are in normalized image coordinates with a top-left origin
/// (the same frame OpportunityFinder works in).
struct LineFeature {
    let centroid: CGPoint
    let direction: CGVector   // unit vector along the principal axis
    let strength: Float       // 0..1, combines linearity and length
    let length: CGFloat       // major-axis extent (≈ 2σ along axis)
    let bounds: CGRect
}

enum LineExtractor {

    /// Extract line features from a contours observation. We only consider
    /// top-level contours (children are usually internal details) and skip
    /// short / noisy ones.
    static func extract(from observation: VNContoursObservation,
                        minPointCount: Int = 12,
                        maxLines: Int = 20) -> [LineFeature] {
        guard observation.topLevelContourCount > 0 else { return [] }

        var lines: [LineFeature] = []
        for i in 0..<observation.topLevelContourCount {
            guard let contour = try? observation.contour(at: i) else { continue }
            guard contour.pointCount >= minPointCount else { continue }
            if let line = lineFeature(from: contour) {
                lines.append(line)
            }
        }

        // Keep only the strongest lines.
        return lines.sorted { $0.strength > $1.strength }
                    .prefix(maxLines)
                    .map { $0 }
    }

    /// 2D PCA over the contour points. Returns nil if the points are too
    /// degenerate to define a meaningful direction.
    private static func lineFeature(from contour: VNContour) -> LineFeature? {
        let pts = contour.normalizedPoints
        guard pts.count >= 8 else { return nil }
        let n = CGFloat(pts.count)

        // Mean (top-left origin: flip y).
        var mx: CGFloat = 0, my: CGFloat = 0
        for p in pts {
            mx += CGFloat(p.x)
            my += 1.0 - CGFloat(p.y)
        }
        mx /= n; my /= n

        // Covariance + bounds.
        var sxx: CGFloat = 0, syy: CGFloat = 0, sxy: CGFloat = 0
        var minX: CGFloat = .infinity, maxX: CGFloat = -.infinity
        var minY: CGFloat = .infinity, maxY: CGFloat = -.infinity
        for p in pts {
            let x = CGFloat(p.x)
            let y = 1.0 - CGFloat(p.y)
            let dx = x - mx
            let dy = y - my
            sxx += dx * dx
            syy += dy * dy
            sxy += dx * dy
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
        }
        sxx /= n; syy /= n; sxy /= n

        let trace = sxx + syy
        let det = sxx * syy - sxy * sxy
        let disc = sqrt(max(0, trace * trace / 4.0 - det))
        let lambda1 = trace / 2.0 + disc   // larger eigenvalue
        let lambda2 = trace / 2.0 - disc   // smaller eigenvalue
        guard lambda1 > 1e-6 else { return nil }

        // Eigenvector for lambda1.
        var vx: CGFloat, vy: CGFloat
        if abs(sxy) > 1e-9 {
            vx = lambda1 - syy
            vy = sxy
        } else if sxx >= syy {
            vx = 1; vy = 0
        } else {
            vx = 0; vy = 1
        }
        let mag = sqrt(vx * vx + vy * vy)
        guard mag > 1e-9 else { return nil }
        vx /= mag; vy /= mag

        // Linearity: how much variance is along the major axis vs. minor.
        let safeMinor = max(lambda2, lambda1 * 0.01)
        let linearityRaw = lambda1 / safeMinor          // 1 = circular blob, ∞ = perfect line
        let linearity = Float(min(linearityRaw, 30.0) / 30.0)  // → 0..1

        let length = 2.0 * sqrt(lambda1)                // ≈ 2σ along axis
        let lengthScore = Float(min(length / 0.30, 1.0))  // saturate at 30% of frame

        let strength = linearity * lengthScore

        let bounds = CGRect(x: minX, y: minY,
                            width: maxX - minX,
                            height: maxY - minY)

        return LineFeature(
            centroid: CGPoint(x: mx, y: my),
            direction: CGVector(dx: vx, dy: vy),
            strength: strength,
            length: length,
            bounds: bounds
        )
    }
}

private extension VNContoursObservation {
    /// Convenience: fetch the i-th top-level contour without IndexPath boilerplate.
    func contour(at i: Int) throws -> VNContour {
        try contour(at: IndexPath(indexes: [i]))
    }
}
