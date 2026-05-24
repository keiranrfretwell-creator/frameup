import AVFoundation
import Combine
import CoreMedia
import Photos
import QuartzCore
import UIKit

final class CameraSession: NSObject, ObservableObject {

    enum AuthState {
        case notDetermined
        case denied
        case authorized
    }

    /// Live = real-time framing overlays, multi-suggestion. Coach = the AI
    /// picks the single best shot it sees and the UI guides the user with
    /// a spotlight + zoom hints until their viewfinder matches it; the
    /// shutter then captures at the lens's native quality.
    enum CaptureMode {
        case live
        case coach
    }

    @Published var authState: AuthState = .notDetermined
    @Published var suggestions: [FramingSuggestion] = []
    @Published var imageAspect: CGFloat = 4.0 / 3.0
    @Published var lastSavedFlash: Date?
    @Published var captureError: String?

    @Published var captureMode: CaptureMode = .live
    /// The single shot the user is currently being coached toward — updated
    /// frame-by-frame from `CoachTracker` once locked. `nil` while
    /// searching, briefly between resets, or in Live mode.
    @Published var coachTarget: FramingSuggestion?

    @Published var zoomPresets: [ZoomPreset] = []
    @Published var videoZoomFactor: CGFloat = 1.0
    @Published var humanZoomFactor: CGFloat = 1.0
    @Published var minVideoZoom: CGFloat = 1.0
    @Published var maxVideoZoom: CGFloat = 1.0

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "frameup.camera.session")
    private let analysisQueue = DispatchQueue(label: "frameup.camera.analysis", qos: .userInitiated)

    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let analyzer = SaliencyAnalyzer()
    private let tracker = SuggestionTracker(capacity: 2)
    private let coachTracker = CoachTracker()

    private var activeDevice: AVCaptureDevice?
    private var oneXVideoZoom: CGFloat = 1.0
    /// Cap zoom to a sensible UX limit even when the device supports more.
    private let maxUserZoom: CGFloat = 15.0

    private let stateLock = NSLock()
    private var _lastAnalysisTime: TimeInterval = 0
    private let analysisInterval: TimeInterval = 1.0 / 3.0

    private var photoDelegate: PhotoCaptureDelegate?

    @MainActor
    func bootstrap() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authState = .authorized
            await configureAndStart()
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            authState = granted ? .authorized : .denied
            if granted { await configureAndStart() }
        default:
            authState = .denied
        }
    }

    private func configureAndStart() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [self] in
                if session.inputs.isEmpty {
                    configureSession()
                }
                if !session.isRunning {
                    session.startRunning()
                }
                cont.resume()
            }
        }
    }

    private func configureSession() {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .photo

        guard let device = Self.selectBackCamera() else { return }
        activeDevice = device

        guard let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            return
        }
        session.addInput(input)

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
        }

        videoOutput.setSampleBufferDelegate(self, queue: analysisQueue)
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }

        if let pConn = photoOutput.connection(with: .video),
           pConn.isVideoOrientationSupported {
            pConn.videoOrientation = .portrait
        }

        // Continuous AF/AE while we run.
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        } catch { }

        // Zoom presets and starting zoom (snap to "1×" if the device has it).
        let presets = ZoomPresetBuilder.presets(for: device)
        let oneX = presets.first(where: { abs($0.humanFactor - 1.0) < 0.01 })
        let oneXVZ = oneX?.videoZoomFactor ?? 1.0
        oneXVideoZoom = oneXVZ

        let starting = oneXVZ
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = starting
            device.unlockForConfiguration()
        } catch { }

        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let portraitAspect = CGFloat(dims.height) / CGFloat(dims.width)

        let cappedMax = min(device.maxAvailableVideoZoomFactor, maxUserZoom)
        let minZoom = device.minAvailableVideoZoomFactor

        DispatchQueue.main.async {
            self.zoomPresets = presets
            self.minVideoZoom = minZoom
            self.maxVideoZoom = cappedMax
            self.videoZoomFactor = starting
            self.humanZoomFactor = starting / oneXVZ
            self.imageAspect = portraitAspect
        }
    }

    private static func selectBackCamera() -> AVCaptureDevice? {
        let preferred: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera,
            .builtInDualWideCamera,
            .builtInDualCamera,
            .builtInWideAngleCamera
        ]
        for type in preferred {
            if let d = AVCaptureDevice.default(type, for: .video, position: .back) {
                return d
            }
        }
        return nil
    }

    func stop() {
        sessionQueue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    // MARK: - Zoom

    /// Sets the device zoom. `requested` is a raw `videoZoomFactor`.
    /// `animated` uses a hardware ramp for smooth preset jumps.
    func setVideoZoom(_ requested: CGFloat, animated: Bool = false) {
        sessionQueue.async { [self] in
            guard let device = activeDevice else { return }
            let cappedMax = min(device.maxAvailableVideoZoomFactor, maxUserZoom)
            let clamped = max(device.minAvailableVideoZoomFactor,
                              min(cappedMax, requested))
            do {
                try device.lockForConfiguration()
                if animated {
                    device.ramp(toVideoZoomFactor: clamped, withRate: 4.0)
                } else {
                    device.videoZoomFactor = clamped
                }
                device.unlockForConfiguration()
                let oneX = oneXVideoZoom
                DispatchQueue.main.async {
                    self.videoZoomFactor = clamped
                    self.humanZoomFactor = clamped / max(oneX, 0.0001)
                }
            } catch { }
        }
    }

    // MARK: - Mode

    /// Toggle between Live (multi-suggestion overlays) and Coach (single
    /// guided shot). Coach leaves zoom under the user's control — the
    /// whole point is for them to learn to dial in the framing themselves.
    @MainActor
    func setMode(_ mode: CaptureMode) {
        guard captureMode != mode else { return }
        captureMode = mode
        suggestions = []
        coachTarget = nil
        analysisQueue.async { [weak self] in
            self?.coachTracker.reset()
        }
    }

    /// Drop the current coach lock so the next frame searches for a fresh
    /// composition. The user calls this via the "New shot" button.
    @MainActor
    func findNewShots() {
        coachTarget = nil
        analysisQueue.async { [weak self] in
            self?.coachTracker.reset()
        }
    }

    // MARK: - Photo capture

    func capturePhoto() {
        sessionQueue.async { [self] in
            let settings = AVCapturePhotoSettings()
            settings.photoQualityPrioritization = .quality

            let delegate = PhotoCaptureDelegate { [weak self] image, error in
                self?.handleCapture(image: image, error: error)
            }
            DispatchQueue.main.async { self.photoDelegate = delegate }
            photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }

    private func handleCapture(image: UIImage?, error: Error?) {
        Task { @MainActor in
            self.photoDelegate = nil
            if let error {
                self.captureError = error.localizedDescription
                return
            }
            guard let image else { return }
            do {
                try await PhotoSaver.save(image: image)
                self.lastSavedFlash = Date()
            } catch {
                self.captureError = error.localizedDescription
            }
        }
    }
}

extension CameraSession: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let mode = captureMode
        switch mode {
        case .live:
            handleLiveFrame(sampleBuffer: sampleBuffer)
        case .coach:
            handleCoachFrame(sampleBuffer: sampleBuffer)
        }
    }

    private func handleLiveFrame(sampleBuffer: CMSampleBuffer) {
        let now = CACurrentMediaTime()
        stateLock.lock()
        let last = _lastAnalysisTime
        if now - last < analysisInterval {
            stateLock.unlock()
            return
        }
        _lastAnalysisTime = now
        stateLock.unlock()

        let fresh = analyzer.analyze(sampleBuffer: sampleBuffer)
        tracker.update(with: fresh)
        let stable = tracker.tracked

        DispatchQueue.main.async { [weak self] in
            self?.suggestions = stable
        }
    }

    private func handleCoachFrame(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        if coachTracker.isLocked {
            // Tracker runs on every frame so spotlight feedback during
            // pinch-zoom is smooth. Reset on confidence collapse and let
            // the next frame restart the search.
            let zoomNow = humanZoomFactor
            guard let result = coachTracker.track(pixelBuffer: pixelBuffer,
                                                  orientation: .right,
                                                  zoom: zoomNow) else {
                coachTracker.reset()
                DispatchQueue.main.async { [weak self] in
                    self?.coachTarget = nil
                }
                return
            }

            let suggestion = FramingSuggestion(
                rect: result.crop,
                score: result.confidence,
                anchor: result.anchor
            )
            DispatchQueue.main.async { [weak self] in
                self?.coachTarget = suggestion
            }
            return
        }

        // Searching for a target — throttle SaliencyAnalyzer like Live mode.
        let now = CACurrentMediaTime()
        stateLock.lock()
        let last = _lastAnalysisTime
        if now - last < analysisInterval {
            stateLock.unlock()
            return
        }
        _lastAnalysisTime = now
        stateLock.unlock()

        let fresh = analyzer.analyze(sampleBuffer: sampleBuffer)
        guard let top = fresh.first,
              let anchor = top.anchor else {
            DispatchQueue.main.async { [weak self] in
                self?.coachTarget = nil
            }
            return
        }
        coachTracker.lockOn(anchor: anchor, crop: top.rect, zoom: humanZoomFactor)
        DispatchQueue.main.async { [weak self] in
            self?.coachTarget = top
        }
    }
}
