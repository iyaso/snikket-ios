//
// MediaAndLocationSheets.swift
//
// Full-screen Media Viewer (photo pinch-to-zoom + AVKit video playback + Save/Share),
// MapKit Location Picker, AVAudioRecorder Voice Note Recorder, AVAudioPlayer playback,
// and XEP-0363 HTTP File Upload coordinator.
//

import AVFoundation
import AVKit
import CoreLocation
import MapKit
import Observation
import Photos
import Shared
import SwiftUI
import TigaseSwift
import UniformTypeIdentifiers

// MARK: - Media Viewer Sheet

struct MediaViewerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let payload: MediaViewerPayload

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var saveToast: String?
    @State private var player: AVPlayer?

    private var isVideo: Bool {
        if let mime = payload.mimeType?.lowercased(), mime.hasPrefix("video/") { return true }
        let ext = (payload.localURL ?? payload.remoteURL)?.pathExtension.lowercased() ?? ""
        return ["mp4", "mov", "m4v", "webm"].contains(ext)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if isVideo, let url = payload.localURL ?? payload.remoteURL {
                    VideoPlayer(player: player ?? AVPlayer(url: url))
                        .ignoresSafeArea(edges: .bottom)
                        .onAppear {
                            let avPlayer = AVPlayer(url: url)
                            player = avPlayer
                            avPlayer.play()
                        }
                        .onDisappear {
                            player?.pause()
                            player = nil
                        }
                } else {
                    photoCanvas
                }

                if let saveToast {
                    VStack {
                        Spacer()
                        Text(saveToast)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .snikketGlassSurface(in: Capsule())
                            .padding(.bottom, 32)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle(payload.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(.white)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if let shareURL = payload.localURL ?? payload.remoteURL {
                        ShareLink(item: shareURL) {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(.white)
                        }
                    }
                    if let localURL = payload.localURL, !isVideo {
                        Button {
                            Task { await savePhotoToLibrary(url: localURL) }
                        } label: {
                            Image(systemName: "arrow.down.to.line")
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("Save to Photos")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var photoCanvas: some View {
        if let localURL = payload.localURL, let uiImage = UIImage(contentsOfFile: localURL.path) {
            zoomableImage(Image(uiImage: uiImage))
        } else if let remoteURL = payload.remoteURL {
            AsyncImage(url: remoteURL) { phase in
                switch phase {
                case .success(let image):
                    zoomableImage(image)
                case .failure:
                    ContentUnavailableView("Could Not Load Media", systemImage: "photo.badge.exclamationmark")
                        .foregroundStyle(.white)
                case .empty:
                    ProgressView().tint(.white)
                @unknown default:
                    EmptyView()
                }
            }
        } else {
            ContentUnavailableView("Media Unavailable", systemImage: "photo")
                .foregroundStyle(.white)
        }
    }

    private func zoomableImage(_ image: Image) -> some View {
        image
            .resizable()
            .scaledToFit()
            .scaleEffect(scale)
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        scale = max(1.0, min(4.0, lastScale * value.magnification))
                    }
                    .onEnded { _ in
                        lastScale = scale
                        if scale < 1.05 {
                            withAnimation(.snappy) {
                                scale = 1.0
                                lastScale = 1.0
                            }
                        }
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    if scale > 1.2 {
                        scale = 1.0
                        lastScale = 1.0
                    } else {
                        scale = 2.4
                        lastScale = 2.4
                    }
                }
            }
    }

    private func savePhotoToLibrary(url: URL) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            showToast("Photo Library access denied")
            return
        }
        guard let image = UIImage(contentsOfFile: url.path) else {
            showToast("Could not read image")
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            showToast("Saved to Photos")
        } catch {
            showToast("Could not save photo")
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.snappy) { saveToast = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation(.smooth) { saveToast = nil }
        }
    }
}

// MARK: - MapKit Location Picker Sheet

struct LocationPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let onSend: (Double, Double) -> Void

    @State private var locationHelper = OneShotLocationFetcher()
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var selectedCoordinate = CLLocationCoordinate2D(latitude: 37.3349, longitude: -122.0090)
    @State private var hasRealFix = false

    var body: some View {
        NavigationStack {
            ZStack {
                Map(position: $cameraPosition) {
                    UserAnnotation()
                    Marker("Selected Pin", coordinate: selectedCoordinate)
                        .tint(SnikketTheme.accent)
                }
                .onMapCameraChange { context in
                    selectedCoordinate = context.region.center
                }
                .mapControls {
                    MapUserLocationButton()
                    MapCompass()
                }
                .ignoresSafeArea(edges: .bottom)

                VStack {
                    Spacer()
                    VStack(spacing: 12) {
                        HStack(spacing: 10) {
                            Image(systemName: "mappin.and.ellipse")
                                .foregroundStyle(SnikketTheme.accent)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hasRealFix ? "Current Location" : "Pinned Location")
                                    .font(.subheadline.weight(.semibold))
                                Text(String(format: "%.5f, %.5f", selectedCoordinate.latitude, selectedCoordinate.longitude))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        Button {
                            onSend(selectedCoordinate.latitude, selectedCoordinate.longitude)
                            dismiss()
                        } label: {
                            Label("Send This Location", systemImage: "paperplane.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .snikketPrimaryButtonStyle()
                    }
                    .padding(16)
                    .snikketGlassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
            .navigationTitle("Share Location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                if let coord = await locationHelper.requestCurrentCoordinate() {
                    selectedCoordinate = coord
                    hasRealFix = true
                    cameraPosition = .region(MKCoordinateRegion(
                        center: coord,
                        span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
                    ))
                }
            }
        }
    }
}

@MainActor
private final class OneShotLocationFetcher: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocationCoordinate2D?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func requestCurrentCoordinate() async -> CLLocationCoordinate2D? {
        await withCheckedContinuation { cont in
            self.continuation = cont
            switch manager.authorizationStatus {
            case .notDetermined:
                manager.requestWhenInUseAuthorization()
            case .authorizedWhenInUse, .authorizedAlways:
                manager.requestLocation()
            default:
                finish(nil)
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                manager.requestLocation()
            case .denied, .restricted:
                finish(nil)
            default:
                break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let coord = locations.first?.coordinate
        Task { @MainActor in finish(coord) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in finish(nil) }
    }

    private func finish(_ coord: CLLocationCoordinate2D?) {
        continuation?.resume(returning: coord)
        continuation = nil
    }
}

// MARK: - Voice Note Recorder & Player

@MainActor
@Observable
final class VoiceNoteRecorder: NSObject {
    var isRecording = false
    var elapsedSeconds: TimeInterval = 0
    var permissionDenied = false

    private var recorder: AVAudioRecorder?
    private var timer: Foundation.Timer?
    private var outputURL: URL?

    func startRecording() async {
        let granted: Bool
        if #available(iOS 17.0, *) {
            granted = await AVAudioApplication.requestRecordPermission()
        } else {
            granted = await withCheckedContinuation { cont in
                AVAudioSession.sharedInstance().requestRecordPermission { cont.resume(returning: $0) }
            }
        }
        guard granted else {
            permissionDenied = true
            return
        }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 24_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ]
            let rec = try AVAudioRecorder(url: url, settings: settings)
            rec.record()
            recorder = rec
            outputURL = url
            elapsedSeconds = 0
            isRecording = true
            timer?.invalidate()
            timer = Foundation.Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.elapsedSeconds = self?.recorder?.currentTime ?? 0
                }
            }
        } catch {
            stopAndDiscard()
        }
    }

    func stopAndReturnFile() -> URL? {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let url = outputURL
        outputURL = nil
        return url
    }

    func stopAndDiscard() {
        let url = stopAndReturnFile()
        if let url { try? FileManager.default.removeItem(at: url) }
    }
}

@MainActor
@Observable
final class VoiceNoteAudioPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = VoiceNoteAudioPlayer()

    var playingMessageId: Int?
    var progress: Double = 0
    var duration: TimeInterval = 0

    private var player: AVAudioPlayer?
    private var timer: Foundation.Timer?

    func togglePlay(messageId: Int, localURL: URL) {
        if playingMessageId == messageId {
            stop()
            return
        }
        stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(contentsOf: localURL)
            p.delegate = self
            p.play()
            player = p
            playingMessageId = messageId
            duration = p.duration
            progress = 0
            timer = Foundation.Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let p = self.player, p.duration > 0 else { return }
                    self.progress = p.currentTime / p.duration
                }
            }
        } catch {
            stop()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player?.stop()
        player = nil
        playingMessageId = nil
        progress = 0
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.stop()
        }
    }
}

// MARK: - HTTP File Upload Helper Bridge

enum MediaUploadCoordinator {
    static func uploadAndSend(fileURL: URL, mimeType: String, filename: String, in key: ChatKey) async throws {
        let accountJid = BareJID(key.account)
        let peerJid = BareJID(key.jid)
        guard let dbChat = DBChatStore.instance.getChat(for: accountJid, with: peerJid) as? DBChat else {
            throw NSError(domain: "SnikketUpload", code: 1, userInfo: [NSLocalizedDescriptionKey: "Chat is not available for file upload."])
        }

        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
        let size = values.fileSize ?? 0
        guard size > 0, let stream = InputStream(url: fileURL) else {
            throw NSError(domain: "SnikketUpload", code: 2, userInfo: [NSLocalizedDescriptionKey: "Selected file is empty or unreadable."])
        }

        let uploadedURL: URL = try await withCheckedThrowingContinuation { continuation in
            HTTPFileUploadHelper.upload(
                forAccount: accountJid,
                filename: filename,
                inputStream: stream,
                filesize: size,
                mimeType: mimeType,
                delegate: nil
            ) { result in
                switch result {
                case .success(let url):
                    continuation.resume(returning: url)
                case .failure(let shareError):
                    switch shareError {
                    case .invalidResponseCode(let url):
                        continuation.resume(returning: url)
                    case .fileTooBig:
                        continuation.resume(throwing: NSError(domain: "SnikketUpload", code: 3, userInfo: [NSLocalizedDescriptionKey: "File exceeds the server's upload size limit."]))
                    case .notSupported:
                        continuation.resume(throwing: NSError(domain: "SnikketUpload", code: 4, userInfo: [NSLocalizedDescriptionKey: "Your server does not support HTTP file uploads."]))
                    default:
                        continuation.resume(throwing: NSError(domain: "SnikketUpload", code: 5, userInfo: [NSLocalizedDescriptionKey: "Upload failed. Check your connection and try again."]))
                    }
                }
            }
        }

        var appendix = ChatAttachmentAppendix()
        appendix.filename = filename
        appendix.mimetype = mimeType
        appendix.filesize = size
        appendix.state = .downloaded

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            MessageEventHandler.sendAttachment(
                chat: dbChat,
                originalUrl: fileURL,
                uploadedUrl: uploadedURL.absoluteString,
                appendix: appendix
            ) {
                cont.resume()
            }
        }
    }
}
