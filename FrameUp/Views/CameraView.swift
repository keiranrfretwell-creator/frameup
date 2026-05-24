import SwiftUI

struct CameraView: View {
    @StateObject private var camera = CameraSession()
    @State private var lockedFreezes: [UUID: LockedFreeze] = [:]
    @State private var pinchAnchorZoom: CGFloat?

    private let displayCap = 2

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch camera.authState {
            case .authorized:
                cameraStack
            case .notDetermined:
                ProgressView().tint(.white)
            case .denied:
                permissionDeniedView
            }
        }
        .task { await camera.bootstrap() }
        .alert("Capture failed",
               isPresented: Binding(
                get: { camera.captureError != nil },
                set: { if !$0 { camera.captureError = nil } }
               )) {
            Button("OK") { camera.captureError = nil }
        } message: {
            Text(camera.captureError ?? "")
        }
    }

    private var cameraStack: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                CameraPreviewView(session: camera.session)
                    .ignoresSafeArea()
                    .gesture(pinchGesture)

                switch camera.captureMode {
                case .live:
                    let displayed = computeDisplayed()
                    FramingOverlay(
                        suggestions: displayed,
                        lockedIDs: Set(lockedFreezes.keys),
                        viewSize: geo.size,
                        imageAspect: camera.imageAspect,
                        onTap: { toggleLock($0) }
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(true)
                case .coach:
                    CoachOverlay(
                        target: camera.coachTarget,
                        viewSize: geo.size,
                        imageAspect: camera.imageAspect,
                        humanZoomFactor: camera.humanZoomFactor
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                }

                VStack {
                    modeSwitcher
                        .padding(.top, 16)
                    if camera.captureMode == .coach && camera.coachTarget != nil {
                        newShotButton
                            .padding(.top, 8)
                    }
                    Spacer()
                    if !camera.zoomPresets.isEmpty {
                        zoomPresetBar
                            .padding(.bottom, 6)
                    }
                    zoomIndicator
                        .padding(.bottom, 12)
                    shutterButton
                        .padding(.bottom, 32)
                }
                .frame(width: geo.size.width, height: geo.size.height)

                if let flash = camera.lastSavedFlash {
                    SaveFlash(triggeredAt: flash)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var modeSwitcher: some View {
        HStack(spacing: 0) {
            modePill(title: "Live", isOn: camera.captureMode == .live) {
                camera.setMode(.live)
                lockedFreezes.removeAll()
            }
            modePill(title: "Coach", isOn: camera.captureMode == .coach) {
                camera.setMode(.coach)
                lockedFreezes.removeAll()
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.55))
        .clipShape(Capsule())
    }

    private var newShotButton: some View {
        Button {
            camera.findNewShots()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                Text("New shot")
            }
            .font(.footnote.bold())
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.55))
            .foregroundColor(.white)
            .clipShape(Capsule())
        }
    }

    private func modePill(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.bold())
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(isOn ? Color.yellow : Color.clear)
                .foregroundColor(isOn ? .black : .white)
                .clipShape(Capsule())
        }
    }

    /// Combine locked freezes (rendered from snapshot rects) with whatever
    /// the tracker is currently producing, capped at `displayCap`.
    private func computeDisplayed() -> [FramingSuggestion] {
        let lockedIDs = Set(lockedFreezes.keys)

        let lockedItems: [FramingSuggestion] = lockedFreezes.map { id, freeze in
            FramingSuggestion(id: id, rect: freeze.rect, score: freeze.score)
        }

        let unlocked = camera.suggestions
            .filter { !lockedIDs.contains($0.id) }
            .prefix(max(0, displayCap - lockedItems.count))

        return lockedItems + unlocked
    }

    private func toggleLock(_ s: FramingSuggestion) {
        if lockedFreezes[s.id] != nil {
            lockedFreezes.removeValue(forKey: s.id)
        } else {
            lockedFreezes[s.id] = LockedFreeze(rect: s.rect, score: s.score)
        }
    }

    private var pinchGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                if pinchAnchorZoom == nil {
                    pinchAnchorZoom = camera.videoZoomFactor
                }
                let anchor = pinchAnchorZoom ?? camera.videoZoomFactor
                camera.setVideoZoom(anchor * value)
            }
            .onEnded { _ in
                pinchAnchorZoom = nil
            }
    }

    private var zoomPresetBar: some View {
        HStack(spacing: 10) {
            ForEach(camera.zoomPresets) { preset in
                let isActive = abs(camera.humanZoomFactor - preset.humanFactor) < 0.05
                Button {
                    camera.setVideoZoom(preset.videoZoomFactor, animated: true)
                } label: {
                    Text(preset.label)
                        .font(.caption.bold().monospacedDigit())
                        .frame(minWidth: 44, minHeight: 32)
                        .background(isActive ? Color.yellow : Color.black.opacity(0.55))
                        .foregroundColor(isActive ? .black : .white)
                        .clipShape(Capsule())
                }
            }
        }
    }

    private var zoomIndicator: some View {
        Text(formatHumanZoom(camera.humanZoomFactor))
            .font(.caption2.bold().monospacedDigit())
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.55))
            .foregroundColor(.white)
            .clipShape(Capsule())
    }

    private var shutterButton: some View {
        Button {
            camera.capturePhoto()
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.white, lineWidth: 4)
                    .frame(width: 76, height: 76)
                Circle()
                    .fill(Color.white)
                    .frame(width: 62, height: 62)
            }
        }
    }

    private var permissionDeniedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill")
                .font(.system(size: 48))
                .foregroundColor(.white.opacity(0.6))
            Text("Camera access denied")
                .font(.headline)
                .foregroundColor(.white)
            Text("Enable camera access in Settings to use FrameUp.")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.yellow)
        }
    }

    private func formatHumanZoom(_ z: CGFloat) -> String {
        if z < 1.0 {
            return String(format: "%.1f×", z)
        }
        if abs(z - z.rounded()) < 0.05 {
            return "\(Int(z.rounded()))×"
        }
        return String(format: "%.1f×", z)
    }
}

struct LockedFreeze: Equatable {
    let rect: CGRect
    let score: Float
}

private struct SaveFlash: View {
    let triggeredAt: Date
    @State private var opacity: Double = 0

    var body: some View {
        Color.white
            .opacity(opacity)
            .onChange(of: triggeredAt) { _, _ in
                opacity = 0.6
                withAnimation(.easeOut(duration: 0.4)) { opacity = 0 }
            }
            .onAppear {
                opacity = 0.6
                withAnimation(.easeOut(duration: 0.4)) { opacity = 0 }
            }
    }
}
