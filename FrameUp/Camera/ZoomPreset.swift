import AVFoundation
import CoreGraphics

/// A user-facing zoom preset (e.g. "0.5×", "1×", "3×") plus the underlying
/// `videoZoomFactor` value to set on the active capture device. Human
/// factors are expressed relative to the wide-angle lens of the device.
struct ZoomPreset: Identifiable, Hashable {
    let id: String
    let label: String
    let humanFactor: CGFloat
    let videoZoomFactor: CGFloat
}

enum ZoomPresetBuilder {

    /// Builds the preset list for the given device by walking its
    /// constituent lenses and the switch-over zoom factors that the
    /// virtual device uses to swap between them.
    static func presets(for device: AVCaptureDevice) -> [ZoomPreset] {
        let constituents = device.constituentDevices
        let switchovers = device.virtualDeviceSwitchOverVideoZoomFactors
            .map { CGFloat(truncating: $0) }

        // Single-camera (non-virtual) device: just one preset at 1×.
        if constituents.isEmpty {
            return [ZoomPreset(id: "p0", label: "1×",
                               humanFactor: 1.0, videoZoomFactor: 1.0)]
        }

        // The wide-angle lens defines the "1×" reference for the user.
        let wideIdx = constituents.firstIndex { $0.deviceType == .builtInWideAngleCamera } ?? 0
        let oneXVideoZoom = videoZoom(forConstituentIndex: wideIdx, switchovers: switchovers)

        var presets: [ZoomPreset] = []
        for i in constituents.indices {
            let videoZoom = videoZoom(forConstituentIndex: i, switchovers: switchovers)
            let human = videoZoom / max(oneXVideoZoom, 0.0001)
            presets.append(ZoomPreset(
                id: "p\(i)",
                label: format(human),
                humanFactor: human,
                videoZoomFactor: videoZoom
            ))
        }
        return presets
    }

    private static func videoZoom(forConstituentIndex i: Int,
                                  switchovers: [CGFloat]) -> CGFloat {
        if i == 0 { return 1.0 }
        let idx = i - 1
        return idx < switchovers.count ? switchovers[idx] : 1.0
    }

    private static func format(_ x: CGFloat) -> String {
        if abs(x - x.rounded()) < 0.05 {
            return "\(Int(x.rounded()))×"
        }
        return String(format: "%.1f×", x)
    }
}
