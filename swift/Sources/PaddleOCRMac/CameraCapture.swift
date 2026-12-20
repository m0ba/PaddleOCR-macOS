import SwiftUI
import AppKit
import AVFoundation
import AVKit
import CoreImage
import UniformTypeIdentifiers
import Shared

enum CameraSourceMode: Int {
    case systemCamera = 0
    case networkStream = 1
}

struct CameraDeviceInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
}

enum CameraAuthState: Equatable {
    case idle
    case requesting
    case authorized
    case denied
    case noDevice
    case failed(String)
}

final class CameraCaptureController: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var devices: [CameraDeviceInfo] = []
    @Published var selectedDeviceID: String = ""
    @Published var authState: CameraAuthState = .idle
    @Published var isRunning = false
    @Published var hasFrame = false
    @Published var previewSize = CGSize.zero
    @Published var networkStatus = ""
    @Published var networkConnected = false
    @Published var networkError = ""
    @Published var frameWarning = ""

    let session = AVCaptureSession()
    let player = AVPlayer()
    /// Drawed preview frame for views that cannot rely on AVCaptureVideoPreviewLayer
    /// (some CMIO camera extensions, e.g. Xiaomi MiCamera, deliver frames here but
    /// show black in the preview layer).
    var onPreviewFrame: ((CGImage?) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.haodoc.paddleocr.camera.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.haodoc.paddleocr.camera.video", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let imageLock = NSLock()
    private var latestCGImage: CGImage?
    private var lastFrameTime = Date.distantPast
    private var videoOutput: AVCaptureVideoDataOutput?
    private var networkOutput: AVPlayerItemVideoOutput?
    private var networkAsset: AVURLAsset?
    private var networkURL: URL?
    private var statusPoll: DispatchWorkItem?
    private var frameWatchdog: DispatchWorkItem?
    private var manualStartAllowed = false

    private static let discoveryTypes: [AVCaptureDevice.DeviceType] = [
        .builtInWideAngleCamera,
        .external,
        .continuityCamera,
        .deskViewCamera
    ]

    deinit {
        NotificationCenter.default.removeObserver(self)
        statusPoll?.cancel()
        frameWatchdog?.cancel()
        if session.isRunning { session.stopRunning() }
    }

    @objc private func sessionRuntimeError(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
        let message = error?.localizedDescription ?? "未知摄像头错误"
        DispatchQueue.main.async {
            self.frameWarning = "摄像头运行出错：\(message)"
        }
    }

    // MARK: Device discovery and permission

    func observeSessionErrors() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sessionRuntimeError(_:)),
            name: .AVCaptureSessionRuntimeError,
            object: session
        )
    }

    private func discoverDevices() -> [AVCaptureDevice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: Self.discoveryTypes,
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices
    }

    private func device(withID id: String) -> AVCaptureDevice? {
        discoverDevices().first(where: { $0.uniqueID == id })
    }

    private func info(for device: AVCaptureDevice) -> CameraDeviceInfo {
        let subtitle: String
        switch device.deviceType {
        case .builtInWideAngleCamera: subtitle = "内置摄像头"
        case .continuityCamera: subtitle = "连续互通 / 网络摄像头"
        case .deskViewCamera: subtitle = "桌面视角"
        default: subtitle = "外接 / 虚拟摄像头"
        }
        return CameraDeviceInfo(id: device.uniqueID, name: device.localizedName, subtitle: subtitle)
    }

    private func applyDevices(_ infos: [CameraDeviceInfo]) {
        devices = infos
        if !infos.contains(where: { $0.id == selectedDeviceID }) {
            selectedDeviceID = infos.first?.id ?? ""
        }
        if infos.isEmpty {
            if authState == .authorized || authState == .idle || authState == .requesting {
                authState = .noDevice
            }
        } else if authState == .noDevice {
            authState = .idle
        }
    }

    func refreshDevices() {
        let infos = discoverDevices().map(info(for:))
        if Thread.isMainThread {
            applyDevices(infos)
        } else {
            DispatchQueue.main.async { self.applyDevices(infos) }
        }
    }

    /// Start the camera only when macOS has already granted permission; this is
    /// called when switching back to camera mode after the first authorization.
    /// Always invoked from the main thread (SwiftUI lifecycle / buttons).
    func activateCameraIfAuthorized() {
        guard manualStartAllowed else {
            DispatchQueue.main.async {
                self.hasFrame = false
                self.previewSize = .zero
                switch self.authState {
                case .authorized, .failed:
                    self.authState = .idle
                default:
                    break
                }
            }
            return
        }
        let infos = discoverDevices().map(info(for:))
        applyDevices(infos)
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            guard !infos.isEmpty else {
                authState = .noDevice
                return
            }
            authState = .authorized
            startSelectedDevice()
        case .notDetermined:
            authState = infos.isEmpty ? .noDevice : .idle
        case .denied, .restricted:
            authState = .denied
        @unknown default:
            authState = .denied
        }
    }

    /// Explicitly request camera access (invoked by the user's "开启摄像头" button).
    func requestCameraAccess() {
        manualStartAllowed = true
        refreshDevices()
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            DispatchQueue.main.async { self.authState = .authorized }
            startSelectedDevice()
        case .notDetermined:
            DispatchQueue.main.async { self.authState = .requesting }
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                DispatchQueue.main.async {
                    guard granted else {
                        self.authState = .denied
                        return
                    }
                    // Some macOS versions hide the device list while the system
                    // prompt is up, so refresh once access has been granted.
                    self.applyDevices(self.discoverDevices().map(self.info(for:)))
                    guard !self.devices.isEmpty else {
                        self.authState = .noDevice
                        return
                    }
                    self.authState = .authorized
                    self.startSelectedDevice()
                }
            }
        case .denied, .restricted:
            DispatchQueue.main.async { self.authState = .denied }
        @unknown default:
            DispatchQueue.main.async { self.authState = .denied }
        }
    }

    func selectDevice(_ id: String) {
        guard id != selectedDeviceID else { return }
        selectedDeviceID = id
        frameWatchdog?.cancel()
        frameWatchdog = nil
        DispatchQueue.main.async {
            self.hasFrame = false
            self.previewSize = .zero
            self.frameWarning = ""
            self.onPreviewFrame?(nil)
            if !self.manualStartAllowed { self.authState = .idle }
        }
        if manualStartAllowed {
            startSelectedDevice()
        }
    }

    /// Stop the camera and require an explicit tap on “启用摄像头” before it
    /// starts again. Used when a panel opens and after a background finish.
    func disarmCamera() {
        manualStartAllowed = false
        stopCamera()
        DispatchQueue.main.async {
            self.hasFrame = false
            self.previewSize = .zero
            self.frameWarning = ""
            self.authState = .idle
            self.onPreviewFrame?(nil)
        }
    }

    func startSelectedDevice() {
        guard manualStartAllowed,
              AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        let id = selectedDeviceID
        guard !id.isEmpty, let dev = device(withID: id) else {
            DispatchQueue.main.async {
                if self.devices.isEmpty { self.authState = .noDevice }
            }
            return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
            self.imageLock.lock()
            self.latestCGImage = nil
            self.imageLock.unlock()
            DispatchQueue.main.async {
                self.previewSize = .zero
                self.onPreviewFrame?(nil)
            }
            self.session.beginConfiguration()
            // Keep the photo preset first (the same configuration that worked
            // with the Xiaomi MiCamera extension before the UI refactor), and
            // fall back to high/medium for cameras that cannot set it.
            if self.session.canSetSessionPreset(.photo) {
                self.session.sessionPreset = .photo
            } else if self.session.canSetSessionPreset(.high) {
                self.session.sessionPreset = .high
            } else if self.session.canSetSessionPreset(.medium) {
                self.session.sessionPreset = .medium
            }
            for input in self.session.inputs { self.session.removeInput(input) }
            for output in self.session.outputs {
                if output !== self.videoOutput { self.session.removeOutput(output) }
            }
            if let old = self.videoOutput, self.session.outputs.contains(old) {
                self.session.removeOutput(old)
            }
            self.videoOutput = nil
            do {
                let input = try AVCaptureDeviceInput(device: dev)
                if self.session.canAddInput(input) {
                    self.session.addInput(input)
                } else {
                    throw NSError(domain: "PaddleOCRCamera", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法添加摄像头输入"])
                }
                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                // BGRA is the only native format exposed by the Xiaomi MiCamera
                // extension and is also supported by the built-in camera.
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
                output.setSampleBufferDelegate(self, queue: self.videoQueue)
                if self.session.canAddOutput(output) {
                    self.session.addOutput(output)
                    self.videoOutput = output
                } else {
                    throw NSError(domain: "PaddleOCRCamera", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法添加摄像头视频输出"])
                }
                self.session.commitConfiguration()
            } catch {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.authState = .failed(error.localizedDescription) }
                return
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            DispatchQueue.main.async {
                self.isRunning = running
                self.authState = running ? .authorized : .failed("摄像头会话未能启动，请检查是否被其他程序占用")
                self.hasFrame = false
                self.frameWarning = ""
                if running { self.scheduleFrameWatchdog(deviceName: dev.localizedName) }
            }
        }
    }

    private func scheduleFrameWatchdog(deviceName: String) {
        frameWatchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.authState == .authorized, !self.hasFrame else { return }
            self.frameWarning = "未收到 \(deviceName) 的画面：请确认手机/虚拟摄像头已连接并开启，或在上方切换其他设备"
        }
        frameWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: work)
    }

    func stopCamera() {
        frameWatchdog?.cancel()
        frameWatchdog = nil
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async {
                self.isRunning = false
                self.hasFrame = false
                self.previewSize = .zero
                self.frameWarning = ""
                self.onPreviewFrame?(nil)
            }
        }
    }

    func stopAll() {
        statusPoll?.cancel()
        statusPoll = nil
        frameWatchdog?.cancel()
        frameWatchdog = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        networkOutput = nil
        networkAsset = nil
        networkURL = nil
        stopCamera()
        DispatchQueue.main.async {
            self.networkConnected = false
            self.networkStatus = ""
            self.networkError = ""
            self.frameWarning = ""
        }
    }

    func setMode(_ mode: CameraSourceMode) {
        switch mode {
        case .systemCamera:
            player.pause()
            if manualStartAllowed {
                activateCameraIfAuthorized()
            } else {
                stopCamera()
                DispatchQueue.main.async {
                    self.hasFrame = false
                    self.previewSize = .zero
                    self.authState = .idle
                }
            }
        case .networkStream:
            stopCamera()
            if player.currentItem != nil {
                player.play()
            }
        }
    }

    // MARK: Capture from camera

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date()
        // ~12 fps gives a smooth small preview and keeps a fresh frame for the shutter.
        if now.timeIntervalSince(lastFrameTime) < 0.08 { return }
        lastFrameTime = now
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        imageLock.lock()
        latestCGImage = cgImage
        imageLock.unlock()
        let newSize = CGSize(width: cgImage.width, height: cgImage.height)
        DispatchQueue.main.async {
            self.onPreviewFrame?(cgImage)
            if self.previewSize != newSize { self.previewSize = newSize }
            if !self.hasFrame { self.hasFrame = true }
            if !self.frameWarning.isEmpty { self.frameWarning = "" }
        }
    }

    /// Safe snapshot for a preview NSView that is created after the first
    /// frame has already arrived (common with CMIO camera extensions).
    func currentPreviewFrame() -> CGImage? {
        imageLock.lock()
        let image = latestCGImage
        imageLock.unlock()
        return image
    }

    private func snapshotCameraImage() -> CGImage? {
        imageLock.lock()
        let image = latestCGImage
        imageLock.unlock()
        return image
    }

    // MARK: Network video stream (AVPlayer)

    func connectNetwork(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            networkError = "请输入视频流地址"
            return
        }
        var normalized = trimmed
        if !normalized.contains("://") { normalized = "http://" + normalized }
        guard let url = URL(string: normalized), let scheme = url.scheme?.lowercased() else {
            networkError = "地址格式无效"
            return
        }
        guard ["http", "https", "file"].contains(scheme) else {
            networkError = "此播放器支持 HLS（.m3u8）、MP4/HTTP 与本地文件；RTSP 请使用摄像头扩展或转成 HLS。"
            return
        }
        statusPoll?.cancel()
        networkError = ""
        networkConnected = false
        networkStatus = "正在连接视频流…"
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ])
        item.add(output)
        networkAsset = asset
        networkOutput = output
        networkURL = url
        player.pause()
        player.isMuted = true
        player.replaceCurrentItem(with: item)
        player.play()
        pollNetworkStatus(attempt: 0)
    }

    private func pollNetworkStatus(attempt: Int) {
        statusPoll?.cancel()
        guard attempt < 80 else {
            networkStatus = "连接超时"
            networkError = "无法读取视频流；请确认地址可在浏览器或 AVPlayer 中播放。"
            return
        }
        guard let item = player.currentItem else { return }
        if let error = item.error {
            networkStatus = "连接失败"
            networkError = describeNetworkError(error)
            return
        }
        switch item.status {
        case .readyToPlay:
            networkConnected = true
            networkStatus = "视频流已连接 · 点击拍照识别"
            networkError = ""
        case .failed:
            networkStatus = "连接失败"
            networkError = describeNetworkError(item.error)
        case .unknown:
            let work = DispatchWorkItem { [weak self] in self?.pollNetworkStatus(attempt: attempt + 1) }
            statusPoll = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        @unknown default:
            break
        }
    }

    private func describeNetworkError(_ error: Error?) -> String {
        let description = error?.localizedDescription ?? "未知播放错误"
        if let scheme = networkURL?.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return "无法播放此 HTTP 视频（\(description)）。请确认地址有效且服务器支持 Range；也可改用 HLS（.m3u8）或本地文件。"
        }
        return description
    }

    private func snapshotNetworkFrame(completion: @escaping (Result<CGImage, Error>) -> Void) {
        guard player.currentItem != nil, let output = networkOutput else {
            completion(.failure(NSError(domain: "PaddleOCRCamera", code: 10, userInfo: [NSLocalizedDescriptionKey: "请先连接视频流"])))
            return
        }
        let time = player.currentTime()
        if output.hasNewPixelBuffer(forItemTime: time),
           let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil),
           let cg = bufferToCGImage(buffer) {
            completion(.success(cg))
            return
        }
        guard let asset = networkAsset else {
            completion(.failure(NSError(domain: "PaddleOCRCamera", code: 11, userInfo: [NSLocalizedDescriptionKey: "视频帧尚未就绪"])))
            return
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.generateCGImageAsynchronously(for: time) { [weak self] cg, _, error in
            if let cg {
                completion(.success(cg))
            } else {
                completion(.failure(error ?? NSError(domain: "PaddleOCRCamera", code: 12, userInfo: [NSLocalizedDescriptionKey: "无法截取当前视频帧"])))
            }
            _ = self
        }
    }

    private func bufferToCGImage(_ buffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let ciImage = CIImage(cvPixelBuffer: buffer)
        return ciContext.createCGImage(ciImage, from: ciImage.extent)
    }

    // MARK: Frame grabbing

    func grabFrame(networkMode: Bool, completion: @escaping (Result<CGImage, Error>) -> Void) {
        let finishOnMain: (Result<CGImage, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }
        if networkMode {
            snapshotNetworkFrame { result in
                switch result {
                case .success(let image):
                    finishOnMain(.success(image))
                case .failure(let error):
                    finishOnMain(.failure(error))
                }
            }
        } else {
            guard let image = snapshotCameraImage() else {
                finishOnMain(.failure(NSError(domain: "PaddleOCRCamera", code: 20, userInfo: [NSLocalizedDescriptionKey: "画面尚未就绪，请稍后再试"])))
                return
            }
            finishOnMain(.success(image))
        }
    }

    func openCameraSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Native preview views

struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewNSView {
        PreviewNSView(session: session)
    }

    func updateNSView(_ nsView: PreviewNSView, context: Context) {
        nsView.setSession(session)
    }

    final class PreviewNSView: NSView {
        private let previewLayer = AVCaptureVideoPreviewLayer()

        init(session: AVCaptureSession) {
            super.init(frame: .zero)
            wantsLayer = true
            layer = CALayer()
            previewLayer.videoGravity = .resizeAspect
            previewLayer.session = session
            layer?.addSublayer(previewLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            previewLayer.frame = bounds
            CATransaction.commit()
        }

        func setSession(_ session: AVCaptureSession) {
            if previewLayer.session !== session {
                previewLayer.session = session
            }
        }
    }
}

/// Draws the CGImage published by the sample-buffer delegate. This works for
/// cameras whose AVCaptureVideoPreviewLayer renders black (notably the Xiaomi
/// MiCamera system extension) while the capture stream itself is healthy.
struct CameraFramePreviewView: NSViewRepresentable {
    let controller: CameraCaptureController
    var fills: Bool = false

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    final class Coordinator {
        weak var controller: CameraCaptureController?
        weak var canvas: PreviewCanvasView?
        init(controller: CameraCaptureController) { self.controller = controller }

        func bind(_ canvas: PreviewCanvasView, controller: CameraCaptureController, fills: Bool) {
            self.controller = controller
            self.canvas = canvas
            canvas.fills = fills
            controller.onPreviewFrame = { [weak canvas] image in
                canvas?.setFrameImage(image)
            }
            canvas.setFrameImage(controller.currentPreviewFrame())
        }
    }

    func makeNSView(context: Context) -> PreviewCanvasView {
        let view = PreviewCanvasView()
        context.coordinator.bind(view, controller: controller, fills: fills)
        return view
    }

    func updateNSView(_ nsView: PreviewCanvasView, context: Context) {
        context.coordinator.bind(nsView, controller: controller, fills: fills)
    }

    final class PreviewCanvasView: NSView {
        private var frameImage: CGImage?
        var fills = false {
            didSet { if oldValue != fills { needsDisplay = true } }
        }

        override var isOpaque: Bool { true }

        func setFrameImage(_ image: CGImage?) {
            frameImage = image
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(bounds)
            guard let frameImage else { return }
            let iw = CGFloat(frameImage.width)
            let ih = CGFloat(frameImage.height)
            guard iw > 0, ih > 0, bounds.width > 1, bounds.height > 1 else { return }
            let image = NSImage(cgImage: frameImage, size: NSSize(width: iw, height: ih))
            if fills {
                // Fill by cropping the source to the destination aspect ratio
                // first. This avoids drawing an oversized destination rect,
                // which is unreliable for some CMIO camera extensions.
                let viewAspect = bounds.width / bounds.height
                let imageAspect = iw / ih
                var src = CGRect(x: 0, y: 0, width: iw, height: ih)
                if imageAspect > viewAspect {
                    let cropW = ih * viewAspect
                    src = CGRect(x: (iw - cropW) / 2, y: 0, width: cropW, height: ih)
                } else {
                    let cropH = iw / viewAspect
                    src = CGRect(x: 0, y: (ih - cropH) / 2, width: iw, height: cropH)
                }
                image.draw(in: bounds, from: src, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.low])
            } else {
                let scale = min(bounds.width / iw, bounds.height / ih)
                let size = CGSize(width: iw * scale, height: ih * scale)
                let rect = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
                image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.low])
            }
        }
    }
}

struct StreamPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerNSView {
        PlayerNSView(player: player)
    }

    func updateNSView(_ nsView: PlayerNSView, context: Context) {
        nsView.setPlayer(player)
    }

    final class PlayerNSView: NSView {
        private let playerLayer = AVPlayerLayer()

        init(player: AVPlayer) {
            super.init(frame: .zero)
            wantsLayer = true
            layer = CALayer()
            playerLayer.player = player
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }

        func setPlayer(_ player: AVPlayer) {
            if playerLayer.player !== player { playerLayer.player = player }
        }
    }
}

// MARK: - Crop / recognition region editor

struct CropSelectorView: NSViewRepresentable {
    let image: CGImage
    @Binding var selection: CGRect

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator {
        var parent: CropSelectorView
        init(_ parent: CropSelectorView) { self.parent = parent }

        func update(_ rect: CGRect) {
            let old = parent.selection
            if abs(old.minX - rect.minX) > 0.0005 || abs(old.minY - rect.minY) > 0.0005 ||
                abs(old.width - rect.width) > 0.0005 || abs(old.height - rect.height) > 0.0005 {
                DispatchQueue.main.async {
                    self.parent.selection = rect
                }
            }
        }
    }

    func makeNSView(context: Context) -> CropNSView {
        let view = CropNSView()
        view.onSelectionChange = { [weak coordinator = context.coordinator] rect in
            coordinator?.update(rect)
        }
        return view
    }

    func updateNSView(_ nsView: CropNSView, context: Context) {
        context.coordinator.parent = self
        nsView.setImage(image)
        if !nsView.isDraggingSelection {
            nsView.setSelection(selection)
        }
    }
}

final class CropNSView: NSView {
    var onSelectionChange: ((CGRect) -> Void)?
    private var image: CGImage?
    private(set) var selection = CGRect(x: 0, y: 0, width: 1, height: 1)
    private(set) var isDraggingSelection = false

    private enum Handle {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }
    private enum DragMode {
        case none
        case move
        case resize(Handle)
        case create
    }

    private var dragMode: DragMode = .none
    private var dragInitialSelection = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var dragStartNormalized = CGPoint.zero
    private var dragMoved = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setImage(_ newImage: CGImage) {
        if image == nil || image?.width != newImage.width || image?.height != newImage.height || image !== newImage {
            image = newImage
            needsDisplay = true
        }
    }

    func setSelection(_ rect: CGRect) {
        let clamped = Self.clampRect(rect)
        if abs(clamped.minX - selection.minX) > 0.0005 || abs(clamped.minY - selection.minY) > 0.0005 ||
            abs(clamped.width - selection.width) > 0.0005 || abs(clamped.height - selection.height) > 0.0005 {
            selection = clamped
            needsDisplay = true
        }
    }

    private func imageRect() -> CGRect {
        let inset = bounds.insetBy(dx: 10, dy: 10)
        guard inset.width > 4, inset.height > 4, let image else { return inset }
        let iw = CGFloat(image.width)
        let ih = CGFloat(image.height)
        guard iw > 0, ih > 0 else { return inset }
        let scale = min(inset.width / iw, inset.height / ih)
        let size = CGSize(width: iw * scale, height: ih * scale)
        return CGRect(x: inset.midX - size.width / 2, y: inset.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func viewRect(for normalized: CGRect) -> CGRect {
        let ir = imageRect()
        return CGRect(
            x: ir.minX + normalized.minX * ir.width,
            y: ir.minY + normalized.minY * ir.height,
            width: normalized.width * ir.width,
            height: normalized.height * ir.height
        )
    }

    private func normalizedPoint(_ point: CGPoint) -> CGPoint {
        let ir = imageRect()
        guard ir.width > 0, ir.height > 0 else { return .zero }
        return CGPoint(
            x: min(1, max(0, (point.x - ir.minX) / ir.width)),
            y: min(1, max(0, (point.y - ir.minY) / ir.height))
        )
    }

    private static func clampRect(_ rect: CGRect) -> CGRect {
        let x = min(1, max(0, rect.minX))
        let y = min(1, max(0, rect.minY))
        let w = min(1 - x, max(0.001, rect.width))
        let h = min(1 - y, max(0.001, rect.height))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func handlePoints() -> [(Handle, CGPoint)] {
        let r = viewRect(for: selection)
        return [
            (.topLeft, CGPoint(x: r.minX, y: r.minY)),
            (.top, CGPoint(x: r.midX, y: r.minY)),
            (.topRight, CGPoint(x: r.maxX, y: r.minY)),
            (.right, CGPoint(x: r.maxX, y: r.midY)),
            (.bottomRight, CGPoint(x: r.maxX, y: r.maxY)),
            (.bottom, CGPoint(x: r.midX, y: r.maxY)),
            (.bottomLeft, CGPoint(x: r.minX, y: r.maxY)),
            (.left, CGPoint(x: r.minX, y: r.midY))
        ]
    }

    private func hitHandle(_ point: CGPoint) -> Handle? {
        let hitRadius: CGFloat = 15
        var best: (Handle, CGFloat)?
        for (handle, hp) in handlePoints() {
            let d = hypot(point.x - hp.x, point.y - hp.y)
            if d <= hitRadius, best == nil || d < best!.1 {
                best = (handle, d)
            }
        }
        return best?.0
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard image != nil, bounds.contains(point) else { return }
        window?.makeFirstResponder(self)
        dragInitialSelection = selection
        dragStartNormalized = normalizedPoint(point)
        dragMoved = false
        isDraggingSelection = true
        if let handle = hitHandle(point) {
            dragMode = .resize(handle)
        } else if viewRect(for: selection).contains(point) {
            dragMode = .move
        } else {
            dragMode = .create
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragModeIsActive else { return }
        let point = convert(event.locationInWindow, from: nil)
        let current = normalizedPoint(point)
        let dx = current.x - dragStartNormalized.x
        let dy = current.y - dragStartNormalized.y
        if abs(dx) > 0.0005 || abs(dy) > 0.0005 { dragMoved = true }

        let ir = imageRect()
        let minNW = max(0.015, 22 / max(1, ir.width))
        let minNH = max(0.015, 22 / max(1, ir.height))
        let initial = dragInitialSelection
        var next = initial

        switch dragMode {
        case .none:
            return
        case .move:
            let nx = min(max(0, initial.minX + dx), 1 - initial.width)
            let ny = min(max(0, initial.minY + dy), 1 - initial.height)
            next = CGRect(x: nx, y: ny, width: initial.width, height: initial.height)
        case .create:
            let x0 = min(dragStartNormalized.x, current.x)
            let y0 = min(dragStartNormalized.y, current.y)
            let x1 = max(dragStartNormalized.x, current.x)
            let y1 = max(dragStartNormalized.y, current.y)
            next = CGRect(
                x: min(x0, 1 - minNW),
                y: min(y0, 1 - minNH),
                width: max(minNW, min(1 - x0, x1 - x0)),
                height: max(minNH, min(1 - y0, y1 - y0))
            )
            next = Self.clampToBounds(next, minW: minNW, minH: minNH)
        case .resize(let handle):
            var l = initial.minX
            var r = initial.maxX
            var t = initial.minY
            var b = initial.maxY
            switch handle {
            case .topLeft:
                l = min(max(0, l + dx), r - minNW)
                t = min(max(0, t + dy), b - minNH)
            case .top:
                t = min(max(0, t + dy), b - minNH)
            case .topRight:
                r = max(min(1, r + dx), l + minNW)
                t = min(max(0, t + dy), b - minNH)
            case .right:
                r = max(min(1, r + dx), l + minNW)
            case .bottomRight:
                r = max(min(1, r + dx), l + minNW)
                b = max(min(1, b + dy), t + minNH)
            case .bottom:
                b = max(min(1, b + dy), t + minNH)
            case .bottomLeft:
                l = min(max(0, l + dx), r - minNW)
                b = max(min(1, b + dy), t + minNH)
            case .left:
                l = min(max(0, l + dx), r - minNW)
            }
            next = CGRect(x: l, y: t, width: r - l, height: b - t)
        }
        next = Self.clampRect(next)
        if next != selection {
            selection = next
            needsDisplay = true
            onSelectionChange?(selection)
        }
    }

    private var dragModeIsActive: Bool {
        if case .none = dragMode { return false }
        return true
    }

    private static func clampToBounds(_ rect: CGRect, minW: CGFloat, minH: CGFloat) -> CGRect {
        var r = clampRect(rect)
        if r.width < minW { r.size.width = min(minW, 1); r.origin.x = min(r.origin.x, 1 - r.width) }
        if r.height < minH { r.size.height = min(minH, 1); r.origin.y = min(r.origin.y, 1 - r.height) }
        return clampRect(r)
    }

    override func mouseUp(with event: NSEvent) {
        isDraggingSelection = false
        if !dragMoved {
            selection = Self.clampRect(dragInitialSelection)
            needsDisplay = true
        } else {
            onSelectionChange?(selection)
        }
        dragMode = .none
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(bounds)

        guard let image else {
            ctx.restoreGState()
            return
        }
        let ir = imageRect()
        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        nsImage.draw(
            in: ir,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
        )

        let sel = viewRect(for: selection)
        // Dim outside selection with even-odd fill
        let dimPath = NSBezierPath(rect: bounds)
        dimPath.appendRect(sel)
        dimPath.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.56).setFill()
        dimPath.fill()

        // Rule-of-thirds guide inside the selection
        NSColor.white.withAlphaComponent(0.30).setStroke()
        let grid = NSBezierPath()
        grid.lineWidth = 0.6
        for i in 1...2 {
            let f = CGFloat(i) / 3
            grid.move(to: CGPoint(x: sel.minX + sel.width * f, y: sel.minY))
            grid.line(to: CGPoint(x: sel.minX + sel.width * f, y: sel.maxY))
            grid.move(to: CGPoint(x: sel.minX, y: sel.minY + sel.height * f))
            grid.line(to: CGPoint(x: sel.maxX, y: sel.minY + sel.height * f))
        }
        grid.stroke()

        // Selection border
        let border = NSBezierPath(rect: sel.insetBy(dx: 1, dy: 1))
        NSColor.black.withAlphaComponent(0.36).setStroke()
        border.lineWidth = 4
        border.stroke()
        NSColor(calibratedRed: 0.08, green: 0.46, blue: 1.0, alpha: 1).setStroke()
        border.lineWidth = 2
        border.stroke()

        // Eight drag handles
        for (_, point) in handlePoints() {
            let outer = NSBezierPath(ovalIn: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14))
            NSColor.white.setFill()
            outer.fill()
            NSColor(calibratedRed: 0.08, green: 0.46, blue: 1.0, alpha: 1).setStroke()
            outer.lineWidth = 2.2
            outer.stroke()
        }
        ctx.restoreGState()
    }
}

// MARK: - Floating camera panel

@MainActor
final class CameraPanelController {
    static let shared = CameraPanelController()
    private var panel: CameraPanel?
    private weak var app: AppState?

    private let panelSize = NSSize(width: 360, height: 430)

    func show(app: AppState) {
        self.app = app
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let panel = CameraPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "摄像头拍照识别"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.backgroundColor = .windowBackgroundColor
        panel.hasShadow = true

        let host = NSHostingView(
            rootView: CameraCaptureSheet()
                .environmentObject(app)
                .background(AppBackground())
        )
        host.frame = NSRect(origin: .zero, size: panelSize)
        host.autoresizingMask = [.width, .height]
        host.sizingOptions = []
        panel.contentView = host
        panel.contentMinSize = panelSize
        panel.contentMaxSize = panelSize
        panel.setContentSize(panelSize)

        panel.onCloseRequested = { [weak self] in
            self?.close()
        }

        // 首次打开时放在主窗口右侧（放不下则叠在主窗口上），之后用户可自由拖动。
        let screenFrame = (NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
        var origin: NSPoint?
        if let saved = UserDefaults.standard.string(forKey: "camera.panel.origin") {
            let p = NSPointFromString(saved)
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.insetBy(dx: -40, dy: -40).contains(p) }) ?? NSScreen.main {
                let vf = screen.visibleFrame
                origin = NSPoint(
                    x: min(max(vf.minX, p.x), max(vf.minX, vf.maxX - panelSize.width)),
                    y: min(max(vf.minY, p.y), max(vf.minY, vf.maxY - panelSize.height))
                )
            }
        }
        if origin == nil {
            let main = NSApp.windows.first(where: { $0 !== panel && $0.isVisible && $0.title == "PaddleOCR" })
            if let main {
                let mf = main.frame
                var x = mf.maxX + 12
                if x + panelSize.width > screenFrame.maxX {
                    x = mf.minX - panelSize.width - 12
                }
                if x < screenFrame.minX {
                    x = mf.midX - panelSize.width / 2
                }
                let y = min(screenFrame.maxY - panelSize.height - 8, max(screenFrame.minY + 8, mf.maxY - panelSize.height))
                origin = NSPoint(x: x.rounded(), y: y.rounded())
            } else {
                origin = NSPoint(
                    x: (screenFrame.midX - panelSize.width / 2).rounded(),
                    y: (screenFrame.midY - panelSize.height / 2).rounded()
                )
            }
        }
        panel.setFrameOrigin(origin!)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = panel
    }

    func close() {
        if let panel {
            UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "camera.panel.origin")
            panel.onCloseRequested = nil
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
        if app?.showCameraSheet == true {
            app?.showCameraSheet = false
        }
    }
}

final class CameraPanel: NSPanel {
    var onCloseRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performClose(_ sender: Any?) {
        if let onCloseRequested {
            onCloseRequested()
        } else {
            super.performClose(sender)
        }
    }
}

struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }
    }
}

// MARK: - Camera capture panel content (360 × 430)

struct CameraCaptureSheet: View {
    @EnvironmentObject private var app: AppState
    @StateObject private var camera = CameraCaptureController()
    @State private var mode: CameraSourceMode = .systemCamera
    @State private var networkURL = ""
    @State private var capturedImage: CGImage?
    @State private var selection = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var isGrabbing = false
    @State private var captureError = ""
    @State private var flashOpacity: Double = 0

    private var currentDevice: CameraDeviceInfo? {
        camera.devices.first(where: { $0.id == camera.selectedDeviceID })
    }

    private var canGrab: Bool {
        guard !isGrabbing else { return false }
        if mode == .systemCamera {
            return camera.authState == .authorized && camera.isRunning && camera.hasFrame
        }
        return camera.networkConnected
    }

    private var canParseNow: Bool {
        app.isModelReady && !app.isProcessing && !app.isDownloading
    }

    private var cropPixelRect: CGRect {
        guard let image = capturedImage else { return .zero }
        let W = CGFloat(image.width)
        let H = CGFloat(image.height)
        let x0 = floor(min(max(selection.minX, 0), 1) * W)
        let y0 = floor(min(max(selection.minY, 0), 1) * H)
        let x1 = ceil(min(max(selection.maxX, 0), 1) * W)
        let y1 = ceil(min(max(selection.maxY, 0), 1) * H)
        let r = CGRect(x: x0, y: y0, width: max(1, x1 - x0), height: max(1, y1 - y0))
        return r.intersection(CGRect(x: 0, y: 0, width: W, height: H))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if let image = capturedImage {
                cropEditor(image: image)
            } else {
                liveCaptureView
            }
        }
        .padding(.horizontal, 9)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .onAppear {
            camera.observeSessionErrors()
            camera.refreshDevices()
            camera.disarmCamera()
        }
        .onDisappear {
            camera.stopAll()
        }
        .onChange(of: mode) { _, newMode in
            captureError = ""
            camera.disarmCamera()
            camera.setMode(newMode)
        }
        .onExitCommand { closePanel() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 5) {
            ZStack {
                WindowDragHandle()
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color.appSecondary.opacity(0.65))
                    .allowsHitTesting(false)
            }
            .frame(width: 16, height: 22)
            .help("拖动窗口")

            IconTile(
                systemName: capturedImage == nil ? "camera.viewfinder" : "crop",
                size: 24,
                colors: [.appAccent, .appIndigo]
            )
            VStack(alignment: .leading, spacing: 0) {
                Text(capturedImage == nil ? "摄像头拍照识别" : "调整识别范围")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                    .lineLimit(1)
                Text(capturedImage == nil ? "取景拍照，拍完可框选识别范围" : "拖动边框或四角，只识别框内区域")
                    .font(.system(size: 8.7))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            Button {
                closePanel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.appSecondary)
                    .frame(width: 22, height: 22)
                    .background(Color.appCard, in: Circle())
                    .overlay(Circle().strokeBorder(Color.appSeparator.opacity(0.6), lineWidth: 0.7))
            }
            .buttonStyle(.plain)
            .help("关闭")
            .accessibilityLabel("关闭摄像头窗口")
        }
    }

    // MARK: Live capture

    private var liveCaptureView: some View {
        VStack(spacing: 6) {
            sourceBar
            viewfinder
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8)
                )
            if !captureError.isEmpty {
                Text(captureError)
                    .font(.system(size: 9.2, weight: .medium))
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            liveFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sourceBar: some View {
        HStack(spacing: 4) {
            PillSegmentedControl(options: [CameraSourceMode.systemCamera, .networkStream], selection: $mode) { value in
                value == .systemCamera ? "摄像头" : "网络视频流"
            }
            Spacer(minLength: 1)
            if mode == .systemCamera {
                Menu {
                    if camera.devices.isEmpty {
                        Text("未检测到摄像头")
                    } else {
                        ForEach(camera.devices) { device in
                            Button {
                                camera.selectDevice(device.id)
                            } label: {
                                HStack {
                                    Text("\(device.name) · \(device.subtitle)")
                                    if device.id == camera.selectedDeviceID { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("刷新摄像头列表") { camera.refreshDevices() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "video.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.appAccent)
                        Text(currentDevice?.name ?? (camera.devices.isEmpty ? "未检测到摄像头" : "选择摄像头"))
                            .font(.system(size: 9.8, weight: .semibold))
                            .foregroundStyle(Color.appLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 7.2, weight: .bold))
                            .foregroundStyle(Color.appSecondary)
                    }
                    .padding(.horizontal, 7)
                    .frame(width: 122, height: 28)
                    .background(Color.appCard, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.appSeparator.opacity(0.65), lineWidth: 0.7)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(currentDevice.map { "\($0.name) · \($0.subtitle)" } ?? "选择摄像头")
                Button {
                    camera.refreshDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.appSecondary)
                        .frame(width: 28, height: 28)
                        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.appSeparator.opacity(0.65), lineWidth: 0.7)
                        )
                }
                .buttonStyle(.plain)
                .help("刷新摄像头列表")
            } else {
                TextField("HLS / MP4 地址…", text: $networkURL)
                    .textFieldStyle(.plain)
                    .font(.system(size: 9.8))
                    .onSubmit { camera.connectNetwork(networkURL) }
                    .padding(.horizontal, 7)
                    .frame(height: 28)
                    .background(Color.appCard, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.appSeparator.opacity(0.65), lineWidth: 0.7)
                    )
                Button("连接") {
                    camera.connectNetwork(networkURL)
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    @ViewBuilder
    private var viewfinder: some View {
        ZStack {
            Color.black.opacity(0.93)
            if mode == .systemCamera {
                systemViewfinderContent
            } else {
                networkViewfinderContent
            }
            Color.white
                .opacity(flashOpacity)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var systemViewfinderContent: some View {
        switch camera.authState {
        case .authorized:
            CameraFramePreviewView(controller: camera)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !camera.hasFrame {
                VStack(spacing: 6) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text("正在等待摄像头画面…")
                        .font(.system(size: 9.8))
                        .foregroundStyle(.white.opacity(0.86))
                    if !camera.frameWarning.isEmpty {
                        Text(camera.frameWarning)
                            .font(.system(size: 8.6))
                            .foregroundStyle(.orange.opacity(0.95))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 230)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("重新连接") { camera.setMode(.systemCamera) }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
                .padding(10)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            VStack {
                HStack {
                    if let device = currentDevice {
                        Label(device.name, systemImage: "video.fill")
                            .font(.system(size: 8.8, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.48), in: Capsule(style: .continuous))
                    }
                    Spacer()
                }
                Spacer()
            }
            .padding(7)
        case .idle:
            VStack(spacing: 9) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                Text("开启摄像头")
                    .font(.system(size: 13.2, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Button("启用摄像头") { camera.requestCameraAccess() }
                    .buttonStyle(PrimaryButtonStyle())
            }
            .padding(12)
        case .requesting:
            VStack(spacing: 6) {
                ProgressView().controlSize(.small).tint(.white)
                Text("正在请求摄像头权限…")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text("请在系统弹窗中点击“允许”")
                    .font(.system(size: 9.2))
                    .foregroundStyle(.white.opacity(0.68))
            }
        case .denied:
            VStack(spacing: 7) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("需要摄像头权限")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                Text("请在“系统设置 → 隐私与安全性 → 摄像头”中允许 PaddleOCR。")
                    .font(.system(size: 9.2))
                    .foregroundStyle(.white.opacity(0.74))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 270)
                HStack(spacing: 6) {
                    Button("打开系统设置") { camera.openCameraSettings() }
                        .buttonStyle(PrimaryButtonStyle())
                    Button("重新检查") { camera.activateCameraIfAuthorized() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(12)
        case .noDevice:
            VStack(spacing: 7) {
                Image(systemName: "video.slash.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.68))
                Text("未检测到可用摄像头")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                Text("请连接 USB 摄像头、启用连续互通相机，或切换到“网络视频流”。")
                    .font(.system(size: 9.2))
                    .foregroundStyle(.white.opacity(0.74))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 260)
                HStack(spacing: 6) {
                    Button("刷新") { camera.activateCameraIfAuthorized() }
                        .buttonStyle(SecondaryButtonStyle())
                    Button("使用网络视频流") { mode = .networkStream }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
            .padding(12)
        case .failed(let message):
            VStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.orange)
                Text("摄像头启动失败")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.system(size: 9.2))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: 270)
                Button("重试") { camera.requestCameraAccess() }
                    .buttonStyle(PrimaryButtonStyle())
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private var networkViewfinderContent: some View {
        if camera.player.currentItem != nil {
            StreamPlayerView(player: camera.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 7) {
                Image(systemName: "network")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
                Text("连接网络视频流")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                Text("支持 HLS、HTTP MP4 与本地文件；连接后点击快门截帧。")
                    .font(.system(size: 9.2))
                    .foregroundStyle(.white.opacity(0.72))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 250)
            }
            .padding(12)
        }
        if !camera.networkStatus.isEmpty {
            VStack {
                HStack(spacing: 5) {
                    if camera.networkConnected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                    } else {
                        ProgressView().controlSize(.small).tint(.white)
                    }
                    Text(camera.networkStatus)
                        .font(.system(size: 8.8, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(
                    LinearGradient(colors: [.clear, Color.black.opacity(0.58)], startPoint: .top, endPoint: .bottom)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                )
                Spacer()
            }
        }
        if !camera.networkError.isEmpty {
            VStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(camera.networkError)
                    .font(.system(size: 9))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
            .padding(11)
            .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var liveFooter: some View {
        VStack(spacing: 4) {
            Text(mode == .systemCamera
                 ? "点快门拍照，拍完可自由框选识别范围"
                 : "点快门截取当前帧，拍完可自由框选识别范围")
                .font(.system(size: 8.6))
                .foregroundStyle(Color.appSecondary)
                .frame(maxWidth: .infinity, alignment: .center)
            ZStack {
                HStack {
                    Button("取消") { closePanel() }
                        .buttonStyle(SecondaryButtonStyle())
                    Spacer()
                }
                ShutterButton(enabled: canGrab, busy: isGrabbing) {
                    grabPhoto()
                }
            }
            .frame(height: 52)
        }
    }

    private func grabPhoto() {
        guard canGrab, !isGrabbing else { return }
        isGrabbing = true
        captureError = ""
        let networkMode = mode == .networkStream
        camera.grabFrame(networkMode: networkMode) { result in
            guard app.showCameraSheet else { return }
            isGrabbing = false
            switch result {
            case .success(let image):
                withAnimation(.easeOut(duration: 0.12)) { flashOpacity = 0.85 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    withAnimation(.easeOut(duration: 0.12)) { flashOpacity = 0 }
                }
                capturedImage = image
                selection = CGRect(x: 0, y: 0, width: 1, height: 1)
                if networkMode {
                    camera.player.pause()
                } else {
                    camera.stopCamera()
                }
            case .failure(let error):
                captureError = error.localizedDescription
            }
        }
    }

    // MARK: Crop editor

    private func cropEditor(image: CGImage) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Button {
                    retake()
                } label: {
                    Label("重拍", systemImage: "camera.rotate")
                }
                .buttonStyle(SecondaryButtonStyle())
                Button {
                    selection = CGRect(x: 0, y: 0, width: 1, height: 1)
                } label: {
                    Label("全图", systemImage: "rectangle.dashed")
                }
                .buttonStyle(SecondaryButtonStyle())
                Button {
                    selection = CGRect(x: 0, y: 0, width: 1, height: 1)
                } label: {
                    Label("重置", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(SecondaryButtonStyle())
                Spacer(minLength: 2)
                Text("\(Int(cropPixelRect.width)) × \(Int(cropPixelRect.height)) px")
                    .font(.system(size: 8.8, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            ZStack {
                Color.black.opacity(0.92)
                CropSelectorView(image: image, selection: $selection)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8)
            )

            Text("拖四角/边缩放 · 拖框内移动 · 从框外拖动可重新框选；只识别框内区域")
                .font(.system(size: 8.5))
                .foregroundStyle(Color.appSecondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !canParseNow {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text(app.modelOn ? "模型正在启动，请稍候再点解析…" : "模型未启动：请先在工作台顶部打开模型开关")
                        .font(.system(size: 8.8, weight: .medium))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !captureError.isEmpty {
                Text(captureError)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 6) {
                Button("取消") { closePanel() }
                    .buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button {
                    parseCroppedPhoto(image: image)
                } label: {
                    Label("解析", systemImage: "play.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!canParseNow)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func retake() {
        captureError = ""
        capturedImage = nil
        selection = CGRect(x: 0, y: 0, width: 1, height: 1)
        if mode == .systemCamera {
            camera.setMode(.systemCamera)
        } else if camera.player.currentItem != nil {
            camera.player.play()
        }
    }

    private func parseCroppedPhoto(image: CGImage) {
        guard canParseNow else {
            captureError = app.modelOn ? "模型正在启动，请稍候" : "请先在工作台顶部启动模型"
            return
        }
        let rect = cropPixelRect
        guard rect.width >= 2, rect.height >= 1, let cropped = image.cropping(to: rect) else {
            captureError = "识别范围无效，请重新框选"
            return
        }
        do {
            let dir = AppPaths.dataRoot.appendingPathComponent("temp/captures", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
            let url = dir.appendingPathComponent("capture-\(formatter.string(from: Date())).jpg")
            let rep = NSBitmapImageRep(cgImage: cropped)
            guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.95]) else {
                captureError = "无法编码裁剪图片"
                return
            }
            try data.write(to: url, options: .atomic)
            CameraPanelController.shared.close()
            app.acceptCapturedImage(url)
        } catch {
            captureError = "保存照片失败：\(error.localizedDescription)"
        }
    }

    private func closePanel() {
        CameraPanelController.shared.close()
    }
}

private struct ShutterButton: View {
    let enabled: Bool
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Color.white.opacity(0.92), lineWidth: 2.5)
                    .frame(width: 48, height: 48)
                if busy {
                    Circle()
                        .fill(Color.white.opacity(0.88))
                        .frame(width: 36, height: 36)
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: enabled ? [.appAccent, .appAccent.opacity(0.82)] : [Color.gray.opacity(0.55), Color.gray.opacity(0.45)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 36, height: 36)
                        .shadow(color: Color.appAccent.opacity(enabled ? 0.35 : 0), radius: 5, x: 0, y: 3)
                    Image(systemName: "camera.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(enabled ? 1 : 0.75))
                }
            }
            .frame(width: 52, height: 52)
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(!enabled || busy)
        .opacity(enabled ? 1 : 0.55)
        .help("拍照")
        .accessibilityLabel("拍照")
    }
}
