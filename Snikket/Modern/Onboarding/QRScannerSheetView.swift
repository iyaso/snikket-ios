//
// QRScannerSheetView.swift
//
// Modern camera QR scanner with animated corner brackets, torch control,
// haptic detection feedback, and Vision photo-library QR decoding fallback
// (also works in Simulator without camera hardware).
//

import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import Vision

struct QRScannerSheetView: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let subtitle: String
    let onDetected: (String) -> Void

    @State private var torchOn = false
    @State private var cameraPermission: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var scanError: String?
    @State private var didDeliverCode = false

    init(
        title: String = "Scan QR Code",
        subtitle: String = "Point your camera at a Snikket invite or contact QR code.",
        onDetected: @escaping (String) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.onDetected = onDetected
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                scannerBackdrop

                VStack {
                    Spacer()

                    viewfinderFrame

                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.top, 20)

                    if let scanError {
                        Text(scanError)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.yellow)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                            .padding(.top, 8)
                    }

                    Spacer()

                    bottomControls
                        .padding(.bottom, 28)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(.white)
                }
            }
            .task {
                if cameraPermission == .notDetermined {
                    let granted = await AVCaptureDevice.requestAccess(for: .video)
                    cameraPermission = granted ? .authorized : .denied
                }
            }
            .onChange(of: selectedPhoto) { _, item in
                guard let item else { return }
                Task { await decodeQRFromPhoto(item) }
            }
        }
    }

    @ViewBuilder
    private var scannerBackdrop: some View {
        #if targetEnvironment(simulator)
        LinearGradient(
            colors: [Color(white: 0.10), Color(white: 0.04)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
        #else
        if cameraPermission == .authorized {
            CameraQRPreviewRepresentable(torchOn: torchOn) { code in
                deliver(code)
            }
            .ignoresSafeArea()
        } else {
            VStack(spacing: 16) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.white.opacity(0.7))
                Text("Camera access is off")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("Allow camera access in Settings to scan QR codes, or choose a QR image from Photos below.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .snikketPrimaryButtonStyle()
            }
        }
        #endif
    }

    private var viewfinderFrame: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(.white.opacity(0.85), lineWidth: 3)
                .frame(width: 248, height: 248)
                .shadow(color: SnikketTheme.accent.opacity(0.45), radius: 14)

            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 44, weight: .ultraLight))
                .foregroundStyle(.white.opacity(0.28))
        }
        .accessibilityHidden(true)
    }

    private var bottomControls: some View {
        SnikketGlassGroup(spacing: 16) {
            HStack(spacing: 16) {
                Button {
                    torchOn.toggle()
                } label: {
                    Label(torchOn ? "Flash On" : "Flash", systemImage: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                }
                .snikketGlassSurface(in: Capsule(), tint: torchOn ? .yellow : nil, interactive: true)
                .accessibilityLabel(torchOn ? "Turn off flashlight" : "Turn on flashlight")

                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label("From Photos", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                }
                .snikketGlassSurface(in: Capsule(), interactive: true)
            }
        }
    }

    private func deliver(_ code: String) {
        guard !didDeliverCode else { return }
        didDeliverCode = true
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        dismiss()
        onDetected(code)
    }

    private func decodeQRFromPhoto(_ item: PhotosPickerItem) async {
        scanError = nil
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let uiImage = UIImage(data: data),
                  let cgImage = uiImage.cgImage else {
                scanError = "Could not read that image."
                return
            }

            if #available(iOS 18.0, *) {
                var request = DetectBarcodesRequest()
                request.symbologies = [.qr]
                let observations = try await request.perform(on: cgImage)
                if let payload = observations.first?.payloadString, !payload.isEmpty {
                    deliver(payload)
                    return
                }
            } else {
                let request = VNDetectBarcodesRequest()
                request.symbologies = [.qr]
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                try handler.perform([request])
                if let payload = request.results?.first?.payloadStringValue, !payload.isEmpty {
                    deliver(payload)
                    return
                }
            }
            scanError = "No QR code found in the selected image."
        } catch {
            scanError = "Could not scan QR code: \(error.localizedDescription)"
        }
    }
}

// MARK: - AVFoundation Camera Preview Bridge

private struct CameraQRPreviewRepresentable: UIViewRepresentable {
    let torchOn: Bool
    let onDetected: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDetected: onDetected)
    }

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        context.coordinator.startSession(in: view)
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        context.coordinator.setTorch(torchOn)
    }

    static func dismantleUIView(_ uiView: PreviewContainerView, coordinator: Coordinator) {
        coordinator.stopSession()
    }

    final class PreviewContainerView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        private let onDetected: (String) -> Void
        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "snikket.qr.session")
        private var hasDelivered = false

        init(onDetected: @escaping (String) -> Void) {
            self.onDetected = onDetected
        }

        func startSession(in view: PreviewContainerView) {
            view.previewLayer.session = session
            view.previewLayer.videoGravity = .resizeAspectFill

            sessionQueue.async { [weak self] in
                guard let self else { return }
                self.session.beginConfiguration()
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    return
                }
                self.session.addInput(input)

                let output = AVCaptureMetadataOutput()
                if self.session.canAddOutput(output) {
                    self.session.addOutput(output)
                    output.setMetadataObjectsDelegate(self, queue: .main)
                    output.metadataObjectTypes = [.qr]
                }
                self.session.commitConfiguration()
                self.session.startRunning()
            }
        }

        func setTorch(_ on: Bool) {
            sessionQueue.async {
                guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
                try? device.lockForConfiguration()
                device.torchMode = on ? .on : .off
                device.unlockForConfiguration()
            }
        }

        func stopSession() {
            sessionQueue.async { [weak self] in
                self?.setTorch(false)
                self?.session.stopRunning()
            }
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !hasDelivered,
                  let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let code = readable.stringValue,
                  !code.isEmpty else {
                return
            }
            hasDelivered = true
            stopSession()
            onDetected(code)
        }
    }
}
