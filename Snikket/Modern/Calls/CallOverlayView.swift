//
// CallOverlayView.swift
//
// Dark Telegram/FaceTime-style Voice & Video Call overlay bridging
// WebRTC (RTCMTLVideoView + CameraPreviewView via UIViewRepresentable),
// JingleManager, and CallKit/PushKit CallManager.
//

import AVFoundation
import Foundation
import Observation
import SwiftUI
import TigaseSwift
import WebRTC

@MainActor
@Observable
final class CallOverlayModel: CallManagerDelegate {
    static let shared = CallOverlayModel()

    var isPresented = false
    var peerName = ""
    var peerJid = ""
    var accountJid = ""
    var isVideoCall = false
    var statusText = "Calling…"
    var isConnected = false
    var connectedAt: Date?
    var isMuted = false
    var isSpeakerOn = false
    var isCameraEnabled = true
    var showDialpad = false

    var remoteVideoTrack: RTCVideoTrack?
    var localCaptureSession: AVCaptureSession?

    private var dtmfQueue = OperationQueue()

    init() {
        dtmfQueue.maxConcurrentOperationCount = 1
    }

    func attachToCallManager() {
        CallManager.initializeCallManager()
        CallManager.instance?.delegate = self
    }

    func startOutgoingCall(account: String, peer: String, video: Bool) {
        Task { @MainActor in
            let audioGranted = await requestMediaAccess(.audio)
            guard audioGranted else {
                AppRouter.shared.incomingURLBannerError = "Microphone access is required to place calls. Enable it in Settings → Privacy → Microphone."
                return
            }
            var media: [Call.Media] = [.audio]
            if video {
                let videoGranted = await requestMediaAccess(.video)
                if videoGranted {
                    media.append(.video)
                }
            }

            attachToCallManager()
            guard let manager = CallManager.instance else {
                AppRouter.shared.incomingURLBannerError = "Calling is currently unavailable on this device."
                return
            }

            let accountJid = BareJID(account)
            let peerJid = BareJID(peer)
            let call = Call(
                account: accountJid,
                with: peerJid,
                sid: UUID().uuidString,
                direction: .outgoing,
                media: media,
                sessionId: nil
            )

            self.accountJid = account
            self.peerJid = peer
            self.peerName = PEPDisplayNameModule.getDisplayName(account: accountJid, for: peerJid)
            self.isVideoCall = media.contains(.video)
            self.statusText = "Calling…"
            self.isConnected = false
            self.connectedAt = nil
            self.isMuted = false
            self.isCameraEnabled = media.contains(.video)

            manager.reportOutgoingCall(call) { result in
                Task { @MainActor in
                    switch result {
                    case .success:
                        self.isPresented = true
                        AppRouter.shared.activeCallPresented = true
                    case .failure(let error):
                        self.isPresented = false
                        AppRouter.shared.activeCallPresented = false
                        AppRouter.shared.incomingURLBannerError = "Could not start call: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func requestMediaAccess(_ type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: type)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    func toggleMute() {
        isMuted.toggle()
        if let manager = CallManager.instance, let call = manager.currentCall {
            manager.muteCall(call, value: isMuted)
        } else {
            CallManager.instance?.localAudioTrack?.isEnabled = !isMuted
        }
    }

    func toggleSpeaker() {
        isSpeakerOn.toggle()
        let on = isSpeakerOn
        RTCDispatcher.dispatchAsync(on: .typeAudioSession) {
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            try? session.overrideOutputAudioPort(on ? .speaker : .none)
            session.unlockForConfiguration()
        }
    }

    func switchCamera() {
        CallManager.instance?.switchCameraDevice()
    }

    func toggleCamera() {
        isCameraEnabled.toggle()
        CallManager.instance?.localVideoTrack?.isEnabled = isCameraEnabled
    }

    func sendDTMF(_ digit: String) {
        if let manager = CallManager.instance {
            didSendDTMF(manager, digit: digit)
        }
    }

    func endCall() {
        if let call = CallManager.instance?.currentCall {
            CallManager.instance?.endCall(call)
        }
        isPresented = false
        AppRouter.shared.activeCallPresented = false
    }

    // MARK: - CallManagerDelegate

    nonisolated func callDidStart(_ sender: CallManager) {
        Task { @MainActor in
            guard let call = sender.currentCall else { return }
            self.accountJid = call.account.stringValue
            self.peerJid = call.jid.stringValue
            self.peerName = PEPDisplayNameModule.getDisplayName(account: call.account, for: call.jid)
            self.isVideoCall = call.media.contains(.video)
            self.localCaptureSession = sender.localCapturer?.captureSession
            self.isPresented = true
            AppRouter.shared.activeCallPresented = true
            self.updateState(call.state)
        }
    }

    nonisolated func callDidEnd(_ sender: CallManager) {
        Task { @MainActor in
            self.remoteVideoTrack = nil
            self.localCaptureSession = nil
            self.isConnected = false
            self.connectedAt = nil
            self.isPresented = false
            AppRouter.shared.activeCallPresented = false
            self.attachToCallManager()
        }
    }

    nonisolated func callStateChanged(_ sender: CallManager) {
        Task { @MainActor in
            if let state = sender.currentCall?.state {
                self.updateState(state)
            }
        }
    }

    nonisolated func didSendDTMF(_ sender: CallManager, digit: String) {
        guard let pc = sender.currentConnection else { return }
        for rtpSender in pc.senders where rtpSender.track?.kind == "audio" {
            Task { @MainActor in
                self.dtmfQueue.addOperation {
                    rtpSender.dtmfSender?.insertDtmf(digit, duration: 0.4, interToneGap: 0.3)
                }
            }
        }
    }

    nonisolated func callManager(_ sender: CallManager, didReceiveLocalVideoCapturer localCapturer: RTCCameraVideoCapturer) {
        Task { @MainActor in
            self.localCaptureSession = localCapturer.captureSession
        }
    }

    nonisolated func callManager(_ sender: CallManager, didReceiveRemoteVideoTrack remoteTrack: RTCVideoTrack) {
        Task { @MainActor in
            self.remoteVideoTrack = remoteTrack
            self.isVideoCall = true
        }
    }

    private func updateState(_ state: Call.State) {
        switch state {
        case .new:
            statusText = "Starting…"
            isConnected = false
        case .calling:
            statusText = "Calling…"
            isConnected = false
        case .ringing:
            statusText = "Ringing…"
            isConnected = false
        case .connecting:
            statusText = "Connecting…"
            isConnected = false
        case .connected:
            statusText = "Connected"
            if !isConnected {
                connectedAt = Date()
            }
            isConnected = true
        case .ended:
            statusText = "Call Ended"
            isConnected = false
        }
    }
}

// MARK: - WebRTC SwiftUI Bridges

private struct RemoteRTCVideoSurface: UIViewRepresentable {
    let track: RTCVideoTrack?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: UIViewRepresentableContext<RemoteRTCVideoSurface>) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFill
        return view
    }

    func updateUIView(_ uiView: RTCMTLVideoView, context: UIViewRepresentableContext<RemoteRTCVideoSurface>) {
        if context.coordinator.currentTrack !== track {
            context.coordinator.currentTrack?.remove(uiView)
            track?.add(uiView)
            context.coordinator.currentTrack = track
        }
    }

    static func dismantleUIView(_ uiView: RTCMTLVideoView, coordinator: Coordinator) {
        coordinator.currentTrack?.remove(uiView)
        coordinator.currentTrack = nil
    }

    final class Coordinator {
        var currentTrack: RTCVideoTrack?
    }
}

private struct LocalCameraPiPSurface: UIViewRepresentable {
    let captureSession: AVCaptureSession?

    func makeUIView(context: UIViewRepresentableContext<LocalCameraPiPSurface>) -> CameraPreviewView {
        let view = CameraPreviewView(frame: .zero)
        view.captureSession = captureSession
        return view
    }

    func updateUIView(_ uiView: CameraPreviewView, context: UIViewRepresentableContext<LocalCameraPiPSurface>) {
        if uiView.captureSession !== captureSession {
            uiView.captureSession = captureSession
        }
    }
}

// MARK: - Dark Telegram / FaceTime Call Overlay

struct CallOverlayView: View {
    @Environment(SnikketStore.self) private var store
    @Bindable var model: CallOverlayModel

    @State private var pipOffset: CGSize = .zero

    private let dialpadRows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        ["*", "0", "#"],
    ]

    var body: some View {
        ZStack {
            // Dark atmospheric backdrop or remote WebRTC video
            if model.isVideoCall, let track = model.remoteVideoTrack {
                RemoteRTCVideoSurface(track: track)
                    .ignoresSafeArea()
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.05, green: 0.09, blue: 0.16),
                        Color(red: 0.03, green: 0.05, blue: 0.10),
                        Color.black,
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            }

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 20)
                    .padding(.top, 16)

                Spacer()

                if !model.isVideoCall || model.remoteVideoTrack == nil {
                    voiceHero
                }

                if model.showDialpad {
                    dialpadGrid
                        .padding(.top, 20)
                        .transition(.scale.combined(with: .opacity))
                }

                Spacer()

                controlDock
                    .padding(.horizontal, 20)
                    .padding(.bottom, 32)
            }

            // Draggable Local Camera PiP
            if model.isVideoCall, model.isCameraEnabled, let session = model.localCaptureSession {
                VStack {
                    HStack {
                        Spacer()
                        LocalCameraPiPSurface(captureSession: session)
                            .frame(width: 112, height: 158)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(.white.opacity(0.28), lineWidth: 1.5)
                            )
                            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
                            .offset(pipOffset)
                            .gesture(
                                DragGesture()
                                    .onChanged { value in pipOffset = value.translation }
                                    .onEnded { _ in withAnimation(.snappy) { pipOffset = .zero } }
                            )
                            .padding(.top, 74)
                            .padding(.trailing, 18)
                    }
                    Spacer()
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
    }

    private var topBar: some View {
        HStack {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                Text("Encrypted Call")
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .snikketGlassSurface(in: Capsule())

            Spacer()

            if model.isVideoCall {
                Button {
                    model.switchCamera()
                } label: {
                    Image(systemName: "camera.rotate.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                }
                .snikketGlassSurface(in: Circle(), interactive: true)
                .accessibilityLabel("Switch camera")
            }
        }
    }

    private var voiceHero: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(SnikketTheme.accent.opacity(0.18))
                    .frame(width: 172, height: 172)
                    .blur(radius: 10)
                Circle()
                    .strokeBorder(.white.opacity(0.14), lineWidth: 1.5)
                    .frame(width: 140, height: 140)
                AvatarBadgeView(
                    displayName: model.peerName.isEmpty ? model.peerJid : model.peerName,
                    seed: model.peerJid.isEmpty ? "call" : model.peerJid,
                    image: model.accountJid.isEmpty ? nil : store.avatarImage(account: model.accountJid, jid: model.peerJid),
                    size: 118
                )
            }

            VStack(spacing: 6) {
                Text(model.peerName.isEmpty ? model.peerJid : model.peerName)
                    .font(.title.bold())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                if let connectedAt = model.connectedAt, model.isConnected {
                    Text(connectedAt, style: .timer)
                        .font(.title3.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.78))
                } else {
                    Text(model.statusText)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.74))
                }
            }
        }
    }

    private var dialpadGrid: some View {
        VStack(spacing: 10) {
            ForEach(dialpadRows, id: \.self) { row in
                HStack(spacing: 14) {
                    ForEach(row, id: \.self) { digit in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            model.sendDTMF(digit)
                        } label: {
                            Text(digit)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 58, height: 58)
                        }
                        .snikketGlassSurface(in: Circle(), interactive: true)
                    }
                }
            }
        }
    }

    private var controlDock: some View {
        SnikketGlassGroup(spacing: 16) {
            HStack(spacing: 16) {
                callControlButton(
                    icon: model.isMuted ? "mic.slash.fill" : "mic.fill",
                    label: model.isMuted ? "Unmute" : "Mute",
                    isActive: model.isMuted
                ) {
                    model.toggleMute()
                }

                callControlButton(
                    icon: model.isSpeakerOn ? "speaker.wave.3.fill" : "speaker.wave.2.fill",
                    label: "Speaker",
                    isActive: model.isSpeakerOn
                ) {
                    model.toggleSpeaker()
                }

                if model.isVideoCall {
                    callControlButton(
                        icon: model.isCameraEnabled ? "video.fill" : "video.slash.fill",
                        label: "Camera",
                        isActive: !model.isCameraEnabled
                    ) {
                        model.toggleCamera()
                    }
                } else {
                    callControlButton(
                        icon: "circle.grid.3x3.fill",
                        label: "Keypad",
                        isActive: model.showDialpad
                    ) {
                        withAnimation(.snappy) { model.showDialpad.toggle() }
                    }
                }

                Button {
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    model.endCall()
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "phone.down.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 60, height: 60)
                            .background(.red, in: Circle())
                        Text("End")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("End call")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .snikketGlassSurface(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }

    private func callControlButton(icon: String, label: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(isActive ? .black : .white)
                    .frame(width: 56, height: 56)
                    .background(isActive ? Color.white : Color.white.opacity(0.16), in: Circle())
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .buttonStyle(.plain)
    }
}
