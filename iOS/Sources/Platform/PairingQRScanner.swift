@preconcurrency import AVFoundation
import SwiftUI
import UIKit

@MainActor
enum PairingCameraAuthorization: Equatable {
    case notDetermined
    case authorized
    case denied
    case unavailable

    static var current: Self {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    static func request() async -> Self {
        guard current != .unavailable else { return .unavailable }
        if current == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        return current
    }
}

struct PairingQRScannerView: UIViewRepresentable {
    let onCode: @MainActor @Sendable (String) -> Void
    let onFailure: @MainActor @Sendable (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCode: onCode, onFailure: onFailure)
    }

    func makeUIView(context: Context) -> PairingCameraPreviewView {
        let view = PairingCameraPreviewView(session: context.coordinator.capture.session)
        context.coordinator.capture.configureAndStart()
        return view
    }

    func updateUIView(_ uiView: PairingCameraPreviewView, context: Context) {}

    static func dismantleUIView(_ uiView: PairingCameraPreviewView, coordinator: Coordinator) {
        coordinator.capture.stop()
    }

    final class Coordinator {
        fileprivate let capture: PairingQRCaptureController

        init(
            onCode: @escaping @MainActor @Sendable (String) -> Void,
            onFailure: @escaping @MainActor @Sendable (String) -> Void
        ) {
            capture = PairingQRCaptureController(onCode: onCode, onFailure: onFailure)
        }
    }
}

final class PairingCameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    private var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    init(session: AVCaptureSession) {
        super.init(frame: .zero)
        previewLayer.session = session
        previewLayer.videoGravity = .resizeAspectFill
        backgroundColor = .black
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

private final class PairingQRCaptureController: @unchecked Sendable {
    let session = AVCaptureSession()

    private let queue = DispatchQueue(
        label: "com.keiraengine.keira.ios.pairing-camera",
        qos: .userInitiated
    )
    private let metadataDelegate: PairingQRMetadataDelegate
    private let onFailure: @MainActor @Sendable (String) -> Void
    private var configured = false

    init(
        onCode: @escaping @MainActor @Sendable (String) -> Void,
        onFailure: @escaping @MainActor @Sendable (String) -> Void
    ) {
        metadataDelegate = PairingQRMetadataDelegate(onCode: onCode)
        self.onFailure = onFailure
    }

    func configureAndStart() {
        queue.async { [self] in
            do {
                if !configured { try configure() }
                guard !session.isRunning else { return }
                session.startRunning()
            } catch {
                let message = error.localizedDescription
                Task { @MainActor [onFailure] in onFailure(message) }
            }
        }
    }

    func stop() {
        queue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configure() throws {
        guard let camera = AVCaptureDevice.default(
            .builtInWideAngleCamera,
            for: .video,
            position: .back
        ) else {
            throw PairingQRScannerError.cameraUnavailable
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .high

        let input = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(input) else { throw PairingQRScannerError.configurationFailed }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { throw PairingQRScannerError.configurationFailed }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(metadataDelegate, queue: .main)
        guard output.availableMetadataObjectTypes.contains(.qr) else {
            throw PairingQRScannerError.qrUnavailable
        }
        output.metadataObjectTypes = [.qr]
        configured = true
    }
}

private final class PairingQRMetadataDelegate: NSObject,
    AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var didConsumeCode = false
    private let onCode: @MainActor @Sendable (String) -> Void

    init(onCode: @escaping @MainActor @Sendable (String) -> Void) {
        self.onCode = onCode
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let value = metadataObjects
            .compactMap({ $0 as? AVMetadataMachineReadableCodeObject })
            .first(where: { $0.type == .qr })?
            .stringValue,
              lock.withLock({
                  guard !didConsumeCode else { return false }
                  didConsumeCode = true
                  return true
              }) else {
            return
        }
        Task { @MainActor [onCode] in onCode(value) }
    }
}

private enum PairingQRScannerError: Error, LocalizedError {
    case cameraUnavailable
    case configurationFailed
    case qrUnavailable

    var errorDescription: String? {
        switch self {
        case .cameraUnavailable: "This device does not have an available rear camera."
        case .configurationFailed: "Keira could not configure the camera for QR scanning."
        case .qrUnavailable: "QR scanning is unavailable on this camera."
        }
    }
}
