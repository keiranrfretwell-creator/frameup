import SwiftUI

/// Coach mode overlay: dims the viewport outside the AI-suggested shot and
/// nudges the user (zoom hint, ready indicator) toward filling the
/// highlighted rect with their viewfinder. Educational rather than
/// automatic — the user is the one who actually frames and shoots, so the
/// final photo is full sensor quality.
struct CoachOverlay: View {

    let target: FramingSuggestion?
    let viewSize: CGSize
    let imageAspect: CGFloat
    /// Current zoom factor relative to the 1× lens (e.g. 1.0, 2.3).
    let humanZoomFactor: CGFloat

    private let readyThreshold: CGFloat = 0.88

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let target {
                let display = displayRect(for: target.rect)
                let match = matchScore(for: target.rect)
                let isReady = match >= readyThreshold

                spotlight(rect: display)
                    .allowsHitTesting(false)

                Rectangle()
                    .stroke(isReady ? Color.green : Color.yellow, lineWidth: 3)
                    .frame(width: display.width, height: display.height)
                    .offset(x: display.minX, y: display.minY)
                    .animation(.easeInOut(duration: 0.2), value: isReady)
                    .allowsHitTesting(false)

                VStack {
                    Spacer().frame(height: 90)
                    coachHint(for: target.rect, match: match, isReady: isReady)
                    Spacer()
                }
                .frame(width: viewSize.width, height: viewSize.height)
                .allowsHitTesting(false)
            } else {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                VStack {
                    Spacer().frame(height: 120)
                    searchingHint
                    Spacer()
                }
                .frame(width: viewSize.width, height: viewSize.height)
                .allowsHitTesting(false)
            }
        }
        .frame(width: viewSize.width, height: viewSize.height,
               alignment: .topLeading)
        .clipped()
    }

    // MARK: - Spotlight

    @ViewBuilder
    private func spotlight(rect: CGRect) -> some View {
        let dim = Color.black.opacity(0.55)
        ZStack(alignment: .topLeading) {
            // top
            dim
                .frame(width: viewSize.width,
                       height: max(0, rect.minY))
            // bottom
            dim
                .frame(width: viewSize.width,
                       height: max(0, viewSize.height - rect.maxY))
                .offset(y: rect.maxY)
            // left
            dim
                .frame(width: max(0, rect.minX),
                       height: max(0, rect.height))
                .offset(y: rect.minY)
            // right
            dim
                .frame(width: max(0, viewSize.width - rect.maxX),
                       height: max(0, rect.height))
                .offset(x: rect.maxX, y: rect.minY)
        }
    }

    // MARK: - Hints

    @ViewBuilder
    private func coachHint(for rect: CGRect, match: CGFloat, isReady: Bool) -> some View {
        if isReady {
            doneIndicator
        } else {
            let widest = max(rect.width, rect.height)
            if widest < 0.85 {
                let target = humanZoomFactor / max(widest, 0.05)
                chip(text: "Zoom to \(formatZoom(target))",
                     system: "plus.magnifyingglass",
                     fg: .black,
                     bg: .yellow)
            } else {
                chip(text: "Aim to fill the box",
                     system: "viewfinder",
                     fg: .white,
                     bg: .black.opacity(0.6))
            }
        }
    }

    private var doneIndicator: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2.bold())
                Text("DONE")
                    .font(.title2.bold())
            }
            Text("Tap shutter")
                .font(.caption.bold())
                .opacity(0.85)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color.green)
        .foregroundColor(.black)
        .clipShape(Capsule())
        .shadow(color: .green.opacity(0.6), radius: 12, y: 0)
    }

    private var searchingHint: some View {
        chip(text: "Looking for a shot…",
             system: "magnifyingglass",
             fg: .white,
             bg: .black.opacity(0.6))
    }

    private func chip(text: String, system: String,
                      fg: Color, bg: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: system)
            Text(text)
        }
        .font(.footnote.bold())
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(bg)
        .foregroundColor(fg)
        .clipShape(Capsule())
    }

    // MARK: - Match scoring

    /// 0..1 measure of how close the user's viewport is to the target shot.
    /// Equal weight on centring and on coverage (subject filling the frame).
    private func matchScore(for rect: CGRect) -> CGFloat {
        let centerOff = max(abs(rect.midX - 0.5), abs(rect.midY - 0.5)) * 2
        let centering = max(0, 1 - centerOff)
        let coverage = max(rect.width, rect.height)
        return centering * 0.5 + coverage * 0.5
    }

    private func formatZoom(_ z: CGFloat) -> String {
        let clamped = max(0.5, min(z, 15.0))
        if abs(clamped - clamped.rounded()) < 0.05 {
            return "\(Int(clamped.rounded()))×"
        }
        return String(format: "%.1f×", clamped)
    }

    // MARK: - Geometry

    /// Map a normalized image-space rect (top-left origin) to the preview
    /// view's coordinates, mirroring `FramingOverlay`'s `.resizeAspectFill`
    /// math so spotlight rects line up with the live image.
    private func displayRect(for normalized: CGRect) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0, imageAspect > 0 else {
            return .zero
        }
        let viewAspect = viewSize.width / viewSize.height

        let displayedW: CGFloat
        let displayedH: CGFloat
        if imageAspect > viewAspect {
            displayedH = viewSize.height
            displayedW = displayedH * imageAspect
        } else {
            displayedW = viewSize.width
            displayedH = displayedW / imageAspect
        }
        let offsetX = (viewSize.width - displayedW) / 2
        let offsetY = (viewSize.height - displayedH) / 2

        return CGRect(
            x: normalized.minX * displayedW + offsetX,
            y: normalized.minY * displayedH + offsetY,
            width: normalized.width * displayedW,
            height: normalized.height * displayedH
        )
    }
}
