import CoreGraphics
import CoreVideo
import Foundation

/// Wraps a saliency heatmap pixel buffer (one-channel float) and provides
/// O(1) rectangle-sum queries via an integral image. Coordinates are
/// normalized 0..1 with a top-left origin, matching the rest of the
/// scoring pipeline. Vision's saliency pixel buffers come back as
/// `kCVPixelFormatType_OneComponent32Float`, typically 64×64.
struct Heatmap {

    let width: Int
    let height: Int
    /// Sum of all pixel values in the heatmap.
    let total: Float

    /// Integral image with extra row/col of zeros at index 0.
    /// `(width+1) × (height+1)` entries, row-major.
    private let integral: [Float]

    init?(pixelBuffer: CVPixelBuffer) {
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        guard w > 0, h > 0 else { return nil }

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard format == kCVPixelFormatType_OneComponent32Float else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let rowFloats = rowBytes / MemoryLayout<Float>.size
        let basePtr = base.assumingMemoryBound(to: Float.self)

        let stride = w + 1
        var integral = [Float](repeating: 0, count: stride * (h + 1))
        var totalSum: Float = 0

        for y in 0..<h {
            let rowPtr = basePtr.advanced(by: rowFloats * y)
            for x in 0..<w {
                let v = max(0, rowPtr[x])    // saliency is non-negative
                totalSum += v
                let here = (y + 1) * stride + (x + 1)
                integral[here] = integral[here - 1]
                              + integral[here - stride]
                              - integral[here - stride - 1]
                              + v
            }
        }

        self.width = w
        self.height = h
        self.total = totalSum
        self.integral = integral
    }

    /// Sum of values in a normalized rect (0..1, top-left origin).
    func sum(in normalized: CGRect) -> Float {
        let x0 = clampInt(Int(floor(normalized.minX * CGFloat(width))), 0, width)
        let y0 = clampInt(Int(floor(normalized.minY * CGFloat(height))), 0, height)
        let x1 = clampInt(Int(ceil(normalized.maxX * CGFloat(width))), 0, width)
        let y1 = clampInt(Int(ceil(normalized.maxY * CGFloat(height))), 0, height)
        guard x1 > x0, y1 > y0 else { return 0 }
        let s = width + 1
        return integral[y1 * s + x1]
             - integral[y0 * s + x1]
             - integral[y1 * s + x0]
             + integral[y0 * s + x0]
    }

    private func clampInt(_ v: Int, _ lo: Int, _ hi: Int) -> Int {
        max(lo, min(hi, v))
    }
}
