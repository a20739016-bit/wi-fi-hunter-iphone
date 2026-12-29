import SwiftUI
import UIKit
import AVFoundation
import CoreImage
import CoreMedia

/// Inline in the radar tab. Keep this view mounted while the permission prompt
/// temporarily deactivates the scene, without starting the camera underneath it.
struct OpticalPanel: View {
    @ObservedObject var model: NearbyModel
    let visible: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @State private var request: UUID?
    @State private var granted = false
    @State private var notice = ""

    private var meet: MeetingRadar { model.meet }
    private var available: Bool { visible && phase == .active && meet.canOptics }
    private var ready: Bool { available && request != nil && granted }
    private var tint: Color { scheme == .dark ? HunterStyle.cyan : HunterStyle.teal }

    private func close() {
        request = nil
        granted = false
        notice = ""
        if meet.opticMode != 0 { meet.stopOptics() }
    }

    private func requestCamera() {
        guard available, request == nil else { return }
        notice = ""
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            meet.startCamera()
        case .notDetermined:
            let id = UUID()
            request = id
            AVCaptureDevice.requestAccess(for: .video) { allowed in
                DispatchQueue.main.async {
                    guard request == id else { return }
                    if allowed {
                        granted = true
                    } else {
                        request = nil
                        notice = "Доступ к камере выключен. Разрешите его в настройках iPhone для WI FI охотник."
                    }
                }
            }
        case .restricted:
            notice = "Доступ к камере ограничен на этом устройстве."
        default:
            notice = "Разрешите доступ к камере в настройках iPhone для WI FI охотник."
        }
    }

    private func tool(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.title3.weight(.medium))
                Text(title).font(.footnote.weight(.semibold)).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundColor(tint)
            .frame(maxWidth: .infinity, minHeight: 54)
            .padding(.vertical, 6)
            .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            tool("Показать метку", "qrcode") {
                notice = ""
                if available { meet.startMarker() }
            }
            tool("Найти камерой", "viewfinder", requestCamera)
        }
    }

    private func header(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundColor(tint).accessibilityHidden(true)
            Text(title).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Закрыть", action: close)
                .font(.subheadline.weight(.semibold)).tint(tint)
                .frame(minHeight: 44).fixedSize(horizontal: true, vertical: false)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var marker: some View {
        VStack(alignment: .leading, spacing: 6) {
            header("Ваша метка", "qrcode")
            hint("Поверните экран к камере собеседника. На втором телефоне нужно нажать «Найти камерой».")
            if let code = meet.markerCode, !code.isEmpty {
                OpticalMarker(code: code).id(code)
            } else {
                ProgressView("Готовим метку…")
            }
        }
    }

    private var cameraTitle: String {
        if meet.reading?.hunterOpticalSector != nil { return "Метка найдена" }
        return meet.expectedCode == nil ? "Ждём метку" : "Наведите на метку"
    }

    private var camera: some View {
        VStack(alignment: .leading, spacing: 6) {
            header(cameraTitle, "viewfinder")
            OpticalCamera(meet: meet) { message in
                guard meet.opticMode == 2 else { return }
                close()
                notice = message
            }
            .frame(maxWidth: .infinity).frame(height: 160)
            .background(Color.black)
            .overlay {
                Image(systemName: "viewfinder")
                    .font(.system(size: 84, weight: .ultraLight))
                    .foregroundColor(.white.opacity(0.85)).shadow(radius: 3)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 15))
            .accessibilityLabel("Предпросмотр задней камеры")
            hint("На втором телефоне нажмите «Показать метку» и поверните экран к этой камере.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if available {
                if meet.opticMode == 1 {
                    marker
                } else if meet.opticMode == 2 {
                    camera
                } else if request != nil {
                    header("Запрашиваем камеру…", "camera")
                } else {
                    controls
                    if !notice.isEmpty {
                        hint(notice)
                    } else {
                        hint("Один показывает метку экраном к другому телефону. Второй наводит на неё заднюю камеру.")
                    }
                }
            }
        }
        .onChange(of: ready) { start in
            guard start, available else { return }
            request = nil
            granted = false
            meet.startCamera()
        }
        .onChange(of: available) { value in
            if !value && !(phase == .inactive && request != nil) { close() }
        }
        .onChange(of: phase) { value in
            if value == .background { close() }
        }
        .onDisappear { close() }
    }
}

private struct OpticalMarker: View {
    let code: String
    @State private var bitmap: CGImage?
    @State private var failed = false

    private func generate() -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(code.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let qr = filter.outputImage else { return nil }
        // Leave four whole white modules on every side, even in dark mode.
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1))
            .cropped(to: qr.extent.insetBy(dx: -4, dy: -4))
        let image = qr.composited(over: white).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(image, from: image.extent)
    }

    var body: some View {
        Group {
            if let bitmap {
                Image(decorative: bitmap, scale: 1).interpolation(.none).resizable().scaledToFit()
                    .frame(maxWidth: 380).padding(5).background(Color.white)
                    .accessibilityElement().accessibilityLabel("QR-метка текущего сеанса радара")
            } else if failed {
                Text("Метка недоступна. Закройте её и попробуйте ещё раз.").font(.footnote)
            } else {
                ProgressView("Готовим метку…")
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            guard bitmap == nil else { return }
            let image = generate()
            failed = image == nil
            bitmap = image
        }
    }
}

// The preview is the only destination for video. The reader receives QR metadata only.
private final class OpticalPreview: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var video: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    private(set) var rotatedAt = -1.0

    override func layoutSubviews() {
        super.layoutSubviews()
        orient()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        orient()
    }

    @discardableResult
    func orient() -> Bool {
        guard let orientation = window?.windowScene?.interfaceOrientation,
              let connection = video.connection, connection.isVideoOrientationSupported else { return false }
        let target: AVCaptureVideoOrientation
        switch orientation {
        case .portrait: target = .portrait
        case .portraitUpsideDown: target = .portraitUpsideDown
        case .landscapeLeft: target = .landscapeLeft
        case .landscapeRight: target = .landscapeRight
        default: return false
        }
        if connection.videoOrientation != target {
            rotatedAt = ProcessInfo.processInfo.systemUptime
            connection.videoOrientation = target
        }
        if connection.isVideoMirroringSupported && connection.isVideoMirrored {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        return !connection.isVideoMirrored
    }

    func offset(_ qr: AVMetadataMachineReadableCodeObject, _ camera: AVCaptureDevice) -> Double? {
        guard let projected = video.transformedMetadataObject(for: qr) as? AVMetadataMachineReadableCodeObject,
              projected.corners.count == 4 else { return nil }
        let points = projected.corners
        var shortest = CGFloat.greatestFiniteMagnitude, longest: CGFloat = 0
        for i in 0..<4 {
            let a = points[i], b = points[(i+1) % 4]
            let side = hypot(a.x-b.x, a.y-b.y)
            guard side.isFinite else { return nil }
            shortest = min(shortest, side)
            longest = max(longest, side)
        }
        // Reject tiny or very oblique detections and objects outside the visible preview.
        let center = CGPoint(x: projected.bounds.midX, y: projected.bounds.midY)
        guard shortest >= 8, longest <= 3 * shortest, bounds.contains(center) else { return nil }
        // Field of view refers to the native landscape sensor width. Convert the
        // full (uncropped) frame to layer points before applying the pinhole model.
        let full = video.layerRectConverted(fromMetadataOutputRect: CGRect(x: 0, y: 0, width: 1, height: 1))
        let width = Double(max(full.width, full.height))
        let fov = Double(camera.activeFormat.videoFieldOfView)
        let zoom = Double(camera.videoZoomFactor)
        guard width.isFinite, width > 0, fov > 0, fov < 180, zoom.isFinite, zoom > 0 else { return nil }
        let focal = width * zoom / (2 * tan(fov * Double.pi / 360))
        let angle = atan2(Double(center.x - full.midX), focal) * 180 / Double.pi
        return angle.isFinite ? angle : nil
    }
}

private struct OpticalCamera: UIViewRepresentable {
    let meet: MeetingRadar
    let failure: (String) -> Void

    func makeCoordinator() -> OpticalReader { OpticalReader(meet, failure) }
    func makeUIView(context: Context) -> OpticalPreview {
        let view = OpticalPreview()
        view.video.videoGravity = .resizeAspectFill
        context.coordinator.open(view)
        return view
    }
    func updateUIView(_ uiView: OpticalPreview, context: Context) {
        uiView.orient()
    }
    static func dismantleUIView(_ uiView: OpticalPreview, coordinator: OpticalReader) {
        coordinator.close(uiView)
    }
}

private final class OpticalReader: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    // All session configuration, starts and stops run on a serial queue. Only the
    // main queue touches the preview, permissions UI and the current meeting.
    private static let queue = DispatchQueue(label: "org.nearbyhunter.optical.camera")
    private let session = AVCaptureSession()
    private let metadata = AVCaptureMetadataOutput()
    private weak var preview: OpticalPreview?
    private weak var meet: MeetingRadar?
    private var device: AVCaptureDevice?
    private var observers: [NSObjectProtocol] = []
    private let failure: (String) -> Void
    private var lastFrame = -1.0

    init(_ meet: MeetingRadar, _ failure: @escaping (String) -> Void) {
        self.meet = meet
        self.failure = failure
        super.init()
    }

    private func configure() -> AVCaptureDevice? {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: camera) else { return nil }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
        guard session.canAddInput(input) else { return nil }
        session.addInput(input)
        guard session.canAddOutput(metadata) else { return nil }
        session.addOutput(metadata)
        guard metadata.availableMetadataObjectTypes.contains(.qr) else { return nil }
        metadata.setMetadataObjectsDelegate(self, queue: .main)
        metadata.metadataObjectTypes = [.qr]
        return camera
    }

    func open(_ view: OpticalPreview) {
        preview = view
        Self.queue.async { [weak self] in
            guard let self else { return }
            let camera = self.configure()
            DispatchQueue.main.async { [weak self] in
                guard let self, let view = self.preview, let meet = self.meet,
                      meet.canOptics, meet.opticMode == 2 else { return }
                guard let camera else {
                    self.failure("Задняя камера недоступна. Закройте другие приложения с камерой и повторите попытку.")
                    return
                }
                self.device = camera
                view.video.session = self.session
                view.orient()
                self.observeInterruptions()
                Self.queue.async {
                    self.session.startRunning()
                    if !self.session.isRunning {
                        DispatchQueue.main.async { [weak self] in self?.interrupted() }
                    }
                }
            }
        }
    }

    private func observeInterruptions() {
        for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) {
                [weak self] _ in self?.interrupted()
            }
            observers.append(observer)
        }
    }

    private func interrupted() {
        guard preview != nil, meet?.opticMode == 2 else { return }
        failure("Камера остановлена. Чтобы продолжить, нажмите «Найти камерой».")
    }

    func close(_ view: OpticalPreview) {
        preview = nil
        device = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        Self.queue.async {
            self.metadata.setMetadataObjectsDelegate(nil, queue: nil)
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async {
                if view.video.session === self.session { view.video.session = nil }
            }
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        DispatchQueue.main.async { [weak self] in self?.inspect(metadataObjects) }
    }

    @MainActor private func inspect(_ metadataObjects: [AVMetadataObject]) {
        guard let preview, let device, let meet, meet.canOptics, meet.opticMode == 2,
              let expected = meet.expectedCode, !expected.isEmpty,
              preview.orient(), let clock = session.synchronizationClock else { return }
        let matches = metadataObjects.compactMap { $0 as? AVMetadataMachineReadableCodeObject }.filter {
            $0.type == .qr && $0.stringValue?.utf8.elementsEqual(expected.utf8) == true
        }
        guard matches.count == 1, let qr = matches.first else { return }
        // Translate capture presentation time to the same uptime used for Core Motion.
        // Never reuse a delayed frame, including after an interface rotation.
        let age = CMTimeSubtract(CMClockGetTime(clock), qr.time).seconds
        guard (-0.02...0.42).contains(age) else { return }
        let stamp = ProcessInfo.processInfo.systemUptime - max(0, age)
        guard stamp > lastFrame, stamp > preview.rotatedAt,
              let degrees = preview.offset(qr, device) else { return }
        lastFrame = stamp
        meet.seeCode(expected, degrees, stamp)
    }
}
