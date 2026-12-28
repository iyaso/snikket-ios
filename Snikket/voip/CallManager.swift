//
// CallManager.swift
//
// Siskin IM
// Copyright (C) 2020 "Tigase, Inc." <office@tigase.com>
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program. Look for COPYING file in the top folder.
// If not, see https://www.gnu.org/licenses/.
//

import UIKit
import CallKit
import PushKit
import WebRTC
import TigaseSwift  
import Shared

class CallManager: NSObject, CXProviderDelegate {
    
    static var isAvailable: Bool {
        let userLocale = NSLocale.current

        if (userLocale.regionCode?.contains("CN") ?? false) ||
            (userLocale.regionCode?.contains("CHN") ?? false) {

            return false
        } else {
            return true
        }
    }
    
    private(set) static var instance: CallManager? = nil;
    
    static func initializeCallManager() {
        if isAvailable {
            if instance == nil {
                instance = CallManager();
            }
        } else {
            instance = nil;
        }
    }
    
    private let pushRegistry: PKPushRegistry;
    
    private let provider: CXProvider;
    private let callController: CXCallController;
    
    private(set) var currentCall: Call?;
    private(set) var currentConnection: RTCPeerConnection?;
    
    weak var delegate: CallManagerDelegate? {
        didSet {
            if currentCall != nil {
                delegate?.callDidStart(self);
                if let peerConnection = self.currentConnection {
                    for transceiver in peerConnection.transceivers {
                        self.peerConnection(peerConnection, didStartReceivingOn: transceiver);
                    }
                }
            }
        }
    }
    
    private var establishingSessions: [JingleManager.Session] = [];
    
    private(set) var session: JingleManager.Session?;
    
    private var localCandidates: [RTCIceCandidate] = [];
    private var reportingIncomingCallUUID: UUID?
    private var pendingRemoteEndUUID: UUID?
    private var ringTimeoutWorkItem: DispatchWorkItem?
    
    private let dispatcher = QueueDispatcher(label: "CallManager");
    
    private override init() {
        let config = CXProviderConfiguration(localizedName: "Snikket");
        if #available(iOS 13.0, *) {
            if let image = UIImage(systemName: "message.fill") {
                config.iconTemplateImageData = image.pngData();
            }
        } else {
            if let image = UIImage(named: "message.fill") {
                config.iconTemplateImageData = image.pngData();
            }
        }
        config.includesCallsInRecents = false;
        config.supportsVideo = true;
        config.maximumCallsPerCallGroup = 1;
        config.maximumCallGroups = 1;
        config.supportedHandleTypes = [.generic];

        provider = CXProvider(configuration: config);
        callController = CXCallController();
        pushRegistry = PKPushRegistry(queue: nil);
        super.init();
        RTCAudioSession.sharedInstance().useManualAudio = true;
        provider.setDelegate(self, queue: nil);
        
        pushRegistry.delegate = self;
        pushRegistry.desiredPushTypes = [.voIP];
    }
    
    private func changeCallState(_ state: Call.State) {
        currentCall?.state = state;
        delegate?.callStateChanged(self);
    }
    
    func reportIncomingCall(_ call: Call, session: JingleManager.Session? = nil, completionHandler: @escaping(Result<Void,Error>)->Void) {
        let resolvedSession = session ?? JingleManager.instance.session(forCall: call)
        let canAccept = dispatcher.sync { () -> Bool in
            guard self.currentCall == nil else {
                return false
            }
            self.currentCall = call
            self.session = resolvedSession
            self.session?.delegate = self
            call.webrtcSid = String(UInt64.random(in: UInt64.min...UInt64.max))
            self.reportingIncomingCallUUID = call.uuid
            self.pendingRemoteEndUUID = nil
            XmppService.instance.onCall = true
            self.changeCallState(.ringing)
            return true
        }
        guard canAccept else {
            completionHandler(.failure(ErrorCondition.conflict))
            return
        }
                
        let update = CXCallUpdate();
        
        let rosterModule: RosterModule? = XmppService.instance.getClient(for: call.account)?.modulesManager.getModule(RosterModule.ID);
        let name = rosterModule?.rosterStore.get(for: JID(call.jid))?.name ?? call.jid.stringValue;
        update.localizedCallerName = name;
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsHolding = false
        provider.configuration.supportsVideo = call.media.contains(.video)
        update.hasVideo = AVCaptureDevice.authorizationStatus(for: .video) == .authorized && call.media.contains(.video)
        update.remoteHandle = CXHandle(type: .generic, value: call.jid.stringValue)
        configureAudioSession()
        provider.reportNewIncomingCall(with: call.uuid, update: update, completion: { err in
            var shouldEndImmediately = false
            self.dispatcher.sync {
                if self.reportingIncomingCallUUID == call.uuid {
                    self.reportingIncomingCallUUID = nil
                }
                if self.pendingRemoteEndUUID == call.uuid {
                    self.pendingRemoteEndUUID = nil
                    shouldEndImmediately = true
                }
            }
            if shouldEndImmediately {
                self.provider.reportCall(with: call.uuid, endedAt: Date(), reason: .remoteEnded)
                self.reset()
                completionHandler(.success(Void()))
                return
            }
            guard let error = err else {
                self.scheduleRingTimeout(for: call, seconds: 45, reason: .unanswered)
                completionHandler(.success(Void()));
                return;
            }

            print("reportNewIncomingCall failed:", error);
            self.reset()

            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                completionHandler(.failure(ErrorCondition.not_authorized));
                AVCaptureDevice.requestAccess(for: .audio, completionHandler: { _ in });
                if call.media.contains(.video) {
                    AVCaptureDevice.requestAccess(for: .video, completionHandler: { _ in });
                }
                return;
            }

            completionHandler(.failure(error));
        })
    }
    
    func reportOutgoingCall(_ call: Call, completionHandler: @escaping(Result<Void,Error>)->Void) {
        let reserved = dispatcher.sync { () -> Bool in
            guard self.currentCall == nil else {
                return false
            }
            self.currentCall = call
            self.localCandidates.removeAll()
            return true
        }
        guard reserved else {
            completionHandler(.failure(ErrorCondition.conflict));
            return;
        }
        
        let rosterModule: RosterModule? = XmppService.instance.getClient(for: call.account)?.modulesManager.getModule(RosterModule.ID);
        let name = rosterModule?.rosterStore.get(for: JID(call.jid))?.name ?? call.jid.stringValue;

        let startCallAction = CXStartCallAction(call: call.uuid, handle: CXHandle(type: .generic, value: call.jid.stringValue));
        startCallAction.isVideo = call.media.contains(.video);
        startCallAction.contactIdentifier = name;
        let transaction = CXTransaction(action: startCallAction);
        print("reporting outgoing call: \(call.uuid)")
        callController.request(transaction, completion: { err in
            guard let error = err else {
                self.changeCallState(.calling);
                self.scheduleRingTimeout(for: call, seconds: 45, reason: .unanswered)
                completionHandler(.success(Void()));
                return;
            }
            print("reportOutgoingCall CXStartCallAction request failed:", error);
            self.reset();
            completionHandler(.failure(error));
        });
        
    }

    func remoteRinging(account: BareJID, sid: String) {
        guard let currentCall = self.currentCall, currentCall.account == account && currentCall.sid == sid && currentCall.direction == .outgoing else {
            return
        }
        DispatchQueue.main.async {
            if currentCall.state == .calling || currentCall.state == .new {
                self.changeCallState(.ringing)
            }
        }
    }

    private func scheduleRingTimeout(for call: Call, seconds: TimeInterval, reason: CXCallEndedReason) {
        cancelRingTimeout()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, let current = self.currentCall, current.uuid == call.uuid else { return }
            if current.state == .new || current.state == .calling || current.state == .ringing {
                print("call ring timeout reached for \(call.sid)")
                if current.direction == .incoming {
                    DBChatHistoryStore.instance.recordCall(
                        account: current.account,
                        with: current.jid,
                        sid: current.sid,
                        direction: .incoming,
                        isVideo: current.media.contains(.video),
                        successful: false,
                        durationSeconds: 0,
                        outcome: .missed,
                        timestamp: current.startedAt,
                        markUnread: true
                    )
                    self.session?.decline(reason: .timeout)
                } else {
                    DBChatHistoryStore.instance.recordCall(
                        account: current.account,
                        with: current.jid,
                        sid: current.sid,
                        direction: .outgoing,
                        isVideo: current.media.contains(.video),
                        successful: false,
                        durationSeconds: 0,
                        outcome: .missed,
                        timestamp: current.startedAt,
                        markUnread: false
                    )
                    self.session?.cancel()
                }
                self.provider.reportCall(with: call.uuid, endedAt: Date(), reason: reason)
                self.reset()
            }
        }
        self.ringTimeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func cancelRingTimeout() {
        ringTimeoutWorkItem?.cancel()
        ringTimeoutWorkItem = nil
    }
    
    func acceptedOutgoingCall(_ call: Call, by jid: JID, completionHandler: @escaping (Result<Void,ErrorCondition>)->Void) {
        guard let currentCall = self.currentCall, call.account == currentCall.account && call.jid == currentCall.jid && call.sid == currentCall.sid else {
            completionHandler(.failure(.item_not_found));
            return;
        }
        
        cancelRingTimeout()
        provider.reportOutgoingCall(with: currentCall.uuid, startedConnectingAt: Date())
        changeCallState(.connecting);
        if currentCall.sessionId != nil {
            self.session = JingleManager.instance.session(forCall: currentCall);
        } else {
            self.session = JingleManager.instance.session(for: call.account, with: jid, sid: call.sid);
        }
        generateLocalDescription(completionHandler: { result in
            switch result {
            case .success(let sdp):
                guard let session = self.session, self.currentCall?.uuid == currentCall.uuid else {
                    completionHandler(.failure(.item_not_found));
                    return
                }
                session.initiate(contents: sdp.contents, bundle: sdp.bundle, completionHandler: { initResult in
                    if case .success = initResult {
                        JingleManager.instance.dispatcher.async {
                            self.sendLocalCandidates()
                        }
                    }
                });
                completionHandler(.success(Void()));
            case .failure(let err):
                completionHandler(.failure(err));
            }
        })
    }
    
    func declinedOutgoingCall(_ call: Call) {
        guard let currentCall = self.currentCall, call.account == currentCall.account && call.jid == currentCall.jid && call.sid == currentCall.sid else {
            return;
        }
        endCall(currentCall);
    }
    
    func terminateCall(for account: BareJID, with jid: BareJID) {
        guard let currentCall = self.currentCall, account == currentCall.account && jid == currentCall.jid else {
            return;
        }
        endCall(currentCall);
    }
    
    private(set) var localVideoSource: RTCVideoSource?;
    private(set) var localVideoTrack: RTCVideoTrack?;
    private(set) var localAudioTrack: RTCAudioTrack?;
    private(set) var localCapturer: RTCCameraVideoCapturer?;
    private(set) var localCameraDeviceID: String?;
    
    func reset() {
        print("resetting call manager");
        cancelRingTimeout()
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = false;
        }
        self.accountConnected = nil
        self.localCandidates.removeAll()
        self.reportingIncomingCallUUID = nil
        self.pendingRemoteEndUUID = nil
        currentCall = nil;
        currentConnection?.close();
        currentConnection = nil;
        if localCapturer != nil {
            localCameraDeviceID = nil;
            localCapturer?.stopCapture(completionHandler: {
                self.localCapturer = nil;
            })
        }
        self.localVideoTrack = nil;
        self.localAudioTrack = nil;
        self.localVideoSource = nil;
        self.session = nil;
        delegate?.callDidEnd(self);
        DispatchQueue.main.async {
            for session in self.establishingSessions {
                _ = session.terminate();
            }
            self.establishingSessions.removeAll();
            (UIApplication.shared.delegate as? AppDelegate)?.initiateBackgroundTask();
        }
        XmppService.instance.onCall = false;
    }
    
    func providerDidReset(_ provider: CXProvider) {
        print("provider did reset!");
        reset();
    }
    
    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard let call = currentCall else {
            action.fail();
            reset();
            return;
        }
         
        initiateWebRTC(for: call, completionHandler: { result in
            guard self.currentCall?.uuid == call.uuid else {
                action.fulfill()
                return
            }
            switch result {
            case .success(_):
                DispatchQueue.main.async {
                    guard self.currentCall?.uuid == call.uuid else { return }
                    self.showCallController();
                }
                if let peerConnection = self.currentConnection {
                    peerConnection.offer(for: VideoCallController.defaultCallConstraints, completionHandler: { sdpOffer, error in
                        guard self.currentCall?.uuid == call.uuid else {
                            action.fulfill()
                            return
                        }
                        guard sdpOffer != nil else {
                            action.fail();
                            return;
                        }
                        print("generated local description:", sdpOffer!.sdp);
                        let (sdp, sid) = SDP.parse(sdpString: sdpOffer!.sdp, creator: .initiator)!;
                        call.webrtcSid = sid;
                        peerConnection.setLocalDescription(RTCSessionDescription(type: .offer, sdp: sdp.toString(withSid: sid)), completionHandler: { err in
                            guard self.currentCall?.uuid == call.uuid else {
                                action.fulfill()
                                return
                            }
                            if err == nil {
                                action.fulfill();
                                // here we need to intiate JingleSession(s)
                                DispatchQueue.main.async {
                                    guard self.currentCall?.uuid == call.uuid else { return }
                                    self.initiateSignaling(sdp, completionHandler: { result in
                                        print("stated session establishment with result:", result);
                                    });
                                }
                            } else {
                                action.fail();
                            }
                        })
                    })
                } else {
                    action.fail();
                }
            case .failure(_):
                action.fail();
            }
        })
    }
    
    private func initiateSignaling(_ sdp: SDP, completionHandler: @escaping (Result<Void,Error>)->Void) {
        guard let call = self.currentCall, let client = XmppService.instance.getClient(for: call.account) else {
            if let call = self.currentCall {
                provider.reportCall(with: call.uuid, endedAt: Date(), reason: .failed);
            }
            reset();
            completionHandler(.failure(ErrorCondition.item_not_found));
            return;
        }
        let presenceModule: PresenceModule? = client.modulesManager.getModule(PresenceModule.ID);
        let presences = presenceModule?.presenceStore.getPresences(for: call.jid)?.values;

        var withJingle: [JID] = [];
        var withJMI: [JID] = [];
        if let presences {
            for presence in presences {
                if let jid = presence.from, let capsNode = presence.capsNode {
                    if let features = DBCapabilitiesCache.instance.getFeatures(for: capsNode) {
                        if features.contains(JingleModule.XMLNS) && features.contains(Jingle.Transport.ICEUDPTransport.XMLNS) && features.contains("urn:xmpp:jingle:apps:rtp:audio") {
                            withJingle.append(jid);
                            if features.contains(JingleModule.MESSAGE_INITIATION_XMLNS) {
                                withJMI.append(jid);
                            }
                        }
                    }
                }
            }
        }

        // Prefer XEP-0353 Jingle Message Initiation (<propose> to bare JID) whenever:
        // - all detected Jingle resources support JMI, OR
        // - no online presence / cached Jingle caps exist yet (e.g. push-woken Android/iOS peer).
        if withJingle.isEmpty || withJMI.count == withJingle.count {
            guard let session = JingleManager.instance.open(for: client.sessionObject, with: JID(call.jid), sid: call.sid, role: .initiator, initiationType: .message) else {
                provider.reportCall(with: call.uuid, endedAt: Date(), reason: .failed);
                reset();
                completionHandler(.failure(ErrorCondition.conflict));
                return;
            }
            call.sessionId = session.id;
            self.session = session;
            session.delegate = self;
            session.initiate(descriptions: call.media.map({ Jingle.MessageInitiationAction.Description(xmlns: "urn:xmpp:jingle:apps:rtp:1", media: $0.rawValue) }), completionHandler: { result in
                switch result {
                case .success:
                    completionHandler(.success(Void()));
                case .failure(let err):
                    self.provider.reportCall(with: call.uuid, endedAt: Date(), reason: .failed);
                    self.reset();
                    completionHandler(.failure(err));
                }
            });
        } else {
            // we need to establish multiple 1-1 sessions...
            self.generateLocalDescription(completionHandler: { result in
                switch result {
                case .failure(let err):
                    self.provider.reportCall(with: call.uuid, endedAt: Date(), reason: .failed);
                    self.reset();
                    completionHandler(.failure(err));
                case .success(let sdp):
                    var established = 0;
                    for jid in withJingle {
                        if let session = JingleManager.instance.open(for: client.sessionObject, with: jid, sid: call.sid, role: .initiator, initiationType: .iq) {
                            session.delegate = self;
                            self.establishingSessions.append(session);
                            established = established + 1;
                            session.initiate(contents: sdp.contents, bundle: sdp.bundle, completionHandler: nil);
                        }
                    }
                    
                    if (established == 0) {
                        self.provider.reportCall(with: call.uuid, endedAt: Date(), reason: .failed);
                        self.reset();
                        completionHandler(.failure(ErrorCondition.conflict));
                    } else {
                        completionHandler(.success(Void()));
                    }
                }
            })
        }
    }
    
    private func generateLocalDescription(completionHandler: @escaping (Result<SDP,ErrorCondition>)->Void) {
        if let peerConnection = self.currentConnection {
            peerConnection.offer(for: VideoCallController.defaultCallConstraints, completionHandler: { (description, error) in
                guard let desc = description, let (sdp, sid) = SDP.parse(sdpString: desc.sdp, creator: .initiator), let webrtcSid = self.currentCall?.webrtcSid else {
                    completionHandler(.failure(.internal_server_error));
                    return;
                }
                peerConnection.setLocalDescription(RTCSessionDescription(type: desc.type, sdp: sdp.toString(withSid: webrtcSid)), completionHandler: { error in
                    guard error == nil else {
                        completionHandler(.failure(.internal_server_error));
                        return;
                    }
                    completionHandler(.success(sdp));
                })
            })
        } else {
            completionHandler(.failure(.item_not_found));
        }
    }
    
    private func initiateWebRTC(for call: Call, completionHandler: @escaping (Result<Void,Error>)->Void) {
        if let module: ExternalServiceDiscoveryModule = XmppService.instance.getClient(for: call.account)?.modulesManager.getModule(ExternalServiceDiscoveryModule.ID) {
            var completed = false
            let lock = NSLock()
            let finishOnce: ([RTCIceServer]) -> Void = { servers in
                lock.lock()
                if completed {
                    lock.unlock()
                    return
                }
                completed = true
                lock.unlock()
                self.initiateWebRTC(for: call, iceServers: servers, completionHandler: completionHandler)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 3.0) {
                finishOnce([])
            }
            module.discover(from: nil, type: nil, completionHandler: { result in
                switch result {
                case .success(let services):
                    var servers: [RTCIceServer] = [];
                    for service in services {
                        if let server = service.rtcIceServer() {
                            servers.append(server);
                        }
                    }
                    finishOnce(servers);
                case .failure(_):
                    finishOnce([]);
                }
            })
        } else {
            initiateWebRTC(for: call, iceServers: [], completionHandler: completionHandler);
        }
    }
    
    private func initiateWebRTC(for call: Call, iceServers: [RTCIceServer], completionHandler: @escaping (Result<Void,Error>)->Void) {
        guard self.currentCall?.uuid == call.uuid else {
            completionHandler(.failure(ErrorCondition.gone))
            return
        }
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = true;
        }
        currentConnection = VideoCallController.initiatePeerConnection(iceServers: iceServers, withDelegate: self);
        if currentConnection != nil {

            self.localAudioTrack = VideoCallController.peerConnectionFactory.audioTrack(withTrackId: "audio-" + UUID().uuidString);
            if let localAudioTrack = self.localAudioTrack {
                currentConnection?.add(localAudioTrack, streamIds: ["RTCmS"]);
            }
            if call.media.contains(.video) && AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
                let videoSource = VideoCallController.peerConnectionFactory.videoSource();
                self.localVideoSource = videoSource;
                let localVideoCapturer = RTCCameraVideoCapturer(delegate: videoSource);
                let localVideoTrack = VideoCallController.peerConnectionFactory.videoTrack(with: videoSource, trackId: "video-" + UUID().uuidString);
                self.localVideoTrack = localVideoTrack;
                self.localCapturer = localVideoCapturer;

                self.currentConnection?.add(localVideoTrack, streamIds: ["RTCmS"]);
                self.delegate?.callManager(self, didReceiveLocalVideoCapturer: localVideoCapturer);

                if let device = RTCCameraVideoCapturer.captureDevices().first(where: { $0.position == .front }) ?? RTCCameraVideoCapturer.captureDevices().first,
                   let format = RTCCameraVideoCapturer.format(for: device, preferredOutputPixelFormat: localVideoCapturer.preferredOutputPixelFormat()) {
                    print("starting video capture on:", device, " with:", format, " fps:", RTCCameraVideoCapturer.fps(for: format));
                    self.localCameraDeviceID = device.uniqueID;
                    localVideoCapturer.startCapture(with: device, format: format, fps: RTCCameraVideoCapturer.fps(for:  format), completionHandler: { error in
                        print("video capturer started!", error as Any);
                    });
                    completionHandler(.success(Void()));
                } else {
                    // Gracefully degrade to audio-only if camera capture is unavailable
                    completionHandler(.success(Void()));
                }
            } else {
                completionHandler(.success(Void()));
            }
        } else {
            completionHandler(.failure(ErrorCondition.internal_server_error));
        }
    }
    
    func configureAudioSession() {
        RTCDispatcher.dispatchAsync(on: RTCDispatcherQueueType.typeAudioSession) {
            let audioSession = RTCAudioSession.sharedInstance()
            audioSession.lockForConfiguration()
            let configuration = RTCAudioSessionConfiguration.webRTC()
            configuration.category = AVAudioSession.Category.playAndRecord.rawValue
            configuration.mode = AVAudioSession.Mode.voiceChat.rawValue
            configuration.categoryOptions = [.allowBluetooth, .allowBluetoothA2DP]
            try? audioSession.setConfiguration(configuration)
            audioSession.unlockForConfiguration()
        }
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        RTCDispatcher.dispatchAsync(on: RTCDispatcherQueueType.typeAudioSession) {
            let rtcSession = RTCAudioSession.sharedInstance()
            rtcSession.lockForConfiguration()
            rtcSession.audioSessionDidActivate(audioSession)
            rtcSession.isAudioEnabled = true
            rtcSession.unlockForConfiguration()
        }
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        RTCDispatcher.dispatchAsync(on: RTCDispatcherQueueType.typeAudioSession) {
            let rtcSession = RTCAudioSession.sharedInstance()
            rtcSession.lockForConfiguration()
            rtcSession.audioSessionDidDeactivate(audioSession)
            rtcSession.isAudioEnabled = false
            rtcSession.unlockForConfiguration()
        }
    }
    
    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        guard let call = currentCall else {
            action.fail();
            reset();
            return;
        }

        guard let session = self.session else {
            action.fail();
            self.reset();
            return;
        }
        
        cancelRingTimeout()
        self.changeCallState(.connecting)
        
        // here we should wait till XMPPClient is connected..
        
        DispatchQueue.main.async {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            }
            if call.media.contains(.video), AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .video) { _ in }
            }
            self.accountConnected = { account in
                guard call.account == account, XmppService.instance.getClient(for: account)?.state ?? .disconnected == .connected else {
                    return;
                }
                self.accountConnected = nil;
                
                self.initiateWebRTC(for: call, completionHandler: { result in
                    switch result {
                    case .success(_):
                        action.fulfill();
                        session.delegate = self;
                        session.accept();
                    case .failure(let err):
                        print("initiateWebRTC failed on incoming answer:", err);
                        action.fail();
                        self.reset();
                    }
                })

                self.showCallController();
            }
            
            self.connectionEstablished(for: call.account);
        }
    }
    
    private var accountConnected: ((BareJID)->Void)?;
    
    func connectionEstablished(for account: BareJID) {
        DispatchQueue.main.async {
            self.accountConnected?(account);
        }
    }
    
    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        let endedCall = self.currentCall
        let session = self.session
        let isIncoming = (endedCall?.direction == .incoming) || (session?.role == .responder)
        let wasAccepted = (session?.state == .accepted) || (endedCall?.state == .connected)
        let durationSeconds = endedCall?.connectedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
        self.reset();
        if let endedCall = endedCall {
            let outcome: ChatCallAppendix.Outcome
            if wasAccepted && durationSeconds > 0 {
                outcome = .completed
            } else if wasAccepted {
                outcome = .completed
            } else if isIncoming {
                outcome = .declined
            } else {
                outcome = .cancelled
            }
            DBChatHistoryStore.instance.recordCall(
                account: endedCall.account,
                with: endedCall.jid,
                sid: endedCall.sid,
                direction: isIncoming ? .incoming : .outgoing,
                isVideo: endedCall.media.contains(.video),
                successful: wasAccepted,
                durationSeconds: durationSeconds,
                outcome: outcome,
                timestamp: endedCall.startedAt,
                markUnread: false
            )
        }
        if let session = session {
            if wasAccepted {
                _ = session.terminate(reason: .success);
            } else if isIncoming {
                _ = session.decline();
            } else {
                _ = session.cancel();
            }
        }
        action.fulfill();
    }
    
    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        localAudioTrack?.isEnabled = !action.isMuted;
        action.fulfill();
    }
    
    func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        delegate?.didSendDTMF(self, digit: action.digits)
        
        action.fulfill();
    }
    
    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        print("operation timed out!");
    }
    
    private func showCallController() {
        Task { @MainActor in
            CallOverlayModel.shared.attachToCallManager()
            CallOverlayModel.shared.callDidStart(self)
        }
    }
    
    func switchCameraDevice() {
        if let localCapturer = self.localCapturer, let deviceID = self.localCameraDeviceID {
            let position = RTCCameraVideoCapturer.captureDevices().first(where: { $0.uniqueID == deviceID })?.position ?? .front;
            if let newCamera = RTCCameraVideoCapturer.captureDevices().first(where: { $0.position != position }), let format = RTCCameraVideoCapturer.format(for: newCamera, preferredOutputPixelFormat: localCapturer.preferredOutputPixelFormat()) {
                self.localCameraDeviceID = newCamera.uniqueID;
                localCapturer.startCapture(with: newCamera, format: format, fps: RTCCameraVideoCapturer.fps(for: format));
            }
        }
    }
    
    func muteCall(_ call: Call, value: Bool) {
        guard let c = self.currentCall, c == call else {
            return;
        }
        
        let muteCallAction = CXSetMutedCallAction(call: call.uuid, muted: value);
        callController.request(CXTransaction(action: muteCallAction), completion: { error in
            if let error = error {
                print("muteCall failed:", error.localizedDescription)
                self.localAudioTrack?.isEnabled = !value
            }
        });
    }
    
    func endCall(_ call: Call) {
        print("endCall(call) called");
        guard let c = self.currentCall, c == call else {
            return;
        }
        print("call has ended!");
        
        DispatchQueue.main.async {
            self.changeCallState(.ended)
        }
        
        let endCallAction = CXEndCallAction(call: c.uuid);
        let transaction = CXTransaction(action: endCallAction);
        callController.request(transaction) { error in
            if let error = error {
                //fatalError(error.localizedDescription)
            }
            self.reset();
        }
    }
    
    func endCall(on account: BareJID?, sid: String?, completionHandler: @escaping ()->Void) {
        print("endCall(on account) called");
        if let call = self.currentCall, call.account == account && call.sid == sid {
            let endCallAction = CXEndCallAction(call: call.uuid);
            let transaction = CXTransaction(action: endCallAction);
            callController.request(transaction) { error in
                self.reset();
                completionHandler();
            }
            print("call has ended! 2");
        } else {
            let endCallAction = CXEndCallAction(call: UUID());
            let transaction = CXTransaction(action: endCallAction);
            callController.request(transaction) { error in
                self.reset();
                completionHandler();
            }
            print("call has ended! 3");
        }
    }
    
    fileprivate func setRemoteDescription(_ remoteDescription: SDP, call: Call, peerConnection: RTCPeerConnection, session: JingleManager.Session, completionHandler: @escaping (Result<Void,Error>)->Void) {
        print("setting remote description");
        peerConnection.setRemoteDescription(RTCSessionDescription(type: call.direction == .incoming ? .offer : .answer, sdp: remoteDescription.toString(withSid: call.webrtcSid!)), completionHandler: { error in
            if let err = error {
                print("failed to set remote description!", err);
                completionHandler(.failure(err));
            } else if call.direction == .incoming {
                session.markRemoteDescriptionApplied()
                //DispatchQueue.main.async {
                print("retrieving current connection");
//                peerConnection.transceivers.forEach({ transceiver in
//                    if (!call.media.contains(.audio)) && transceiver.mediaType == .audio {
//                        transceiver.stop();
//                    }
//                    if (!call.media.contains(.video)) && transceiver.mediaType == .video {
//                        transceiver.stop();
//                    }
//                });
                print("generating answer");
                peerConnection.answer(for: VideoCallController.defaultCallConstraints, completionHandler: { (sdpAnswer, error) in
                    if let err = error {
                        print("answer generation failed:", err);
                        completionHandler(.failure(err));
                    } else {
                        print("setting local description:", sdpAnswer!.sdp);
                        peerConnection.setLocalDescription(sdpAnswer!, completionHandler: { error in
                            if let err = error {
                                print("answer generation failed:", err);
                                completionHandler(.failure(err));
                            } else {
                                print("sending answer to remote client");
                                let (sdp, sid) = SDP.parse(sdpString: sdpAnswer!.sdp, creator: .responder)!;
                                _ = session.accept(contents: sdp.contents, bundle: sdp.bundle, completionHandler: nil)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: {
                                    self.sendLocalCandidates();
                                })
                                completionHandler(.success(Void()));
                            }
                        });
                    }
                })
                //}
            } else {
                session.markRemoteDescriptionApplied()
                completionHandler(.success(Void()));
            }
        })
    }
}

class Call: Equatable {
    static func == (lhs: Call, rhs: Call) -> Bool {
        return lhs.account == rhs.account && lhs.jid == rhs.jid && lhs.sid == rhs.sid;
    }
    
    
    let account: BareJID;
    let jid: BareJID;
    let uuid: UUID;
    
    let direction: Direction;
    let sid: String;
    let media: [Media]
    
    var sessionId: String?;
    
    var state: State = .new;
    let startedAt: Date = Date();
    var connectedAt: Date?;
    
    fileprivate var webrtcSid: String?;
    
    init(account: BareJID, with jid: BareJID, sid: String, direction: Direction, media: [Media], sessionId: String?) {
        self.uuid = UUID();
        self.account = account;
        self.sessionId = sessionId;
        self.jid = jid;
        self.media = media;
        self.sid = sid;
        self.direction = direction;
    }
    
    enum Media: String {
        case audio
        case video
        
        static func from(string: String?) -> Media? {
            guard let v = string else {
                return nil;
            }
            return Media(rawValue: v);
        }
        
        var avmedia: AVMediaType {
            switch self {
            case .audio:
                return .audio
            case .video:
                return .video;
            }
        }
    }

    enum Direction {
        case incoming
        case outgoing
    }
    
    enum State {
        case new
        case calling
        case ringing
        case connecting
        case connected
        case ended
    }

}

protocol CallManagerDelegate: class {
    
    func callDidStart(_ sender: CallManager);
    func callDidEnd(_ sender: CallManager);
    func callStateChanged(_ sender: CallManager);
    func didSendDTMF(_ sender: CallManager, digit: String)
    
    func callManager(_ sender: CallManager, didReceiveLocalVideoCapturer localCapturer: RTCCameraVideoCapturer);
    func callManager(_ sender: CallManager, didReceiveRemoteVideoTrack remoteTrack: RTCVideoTrack);

    
}

extension CallManager: RTCPeerConnectionDelegate {
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {
        print("signaling state:", stateChanged.rawValue);
    }
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
    }
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {
    }
    
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {
    }
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        print("ICE connection state changed:", newState.rawValue)
        switch newState {
        case .failed, .closed:
            guard let call = self.currentCall else {
                return;
            }
            self.endCall(call);
        case .connected, .completed:
            DispatchQueue.main.async {
                if let call = self.currentCall, call.connectedAt == nil {
                    call.connectedAt = Date()
                    if call.direction == .outgoing {
                        self.provider.reportOutgoingCall(with: call.uuid, connectedAt: call.connectedAt!)
                    }
                }
                self.changeCallState(.connected);
            }
        default:
            break;
        }
    }
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
    }
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        JingleManager.instance.dispatcher.async {
            self.localCandidates.append(candidate);
            self.sendLocalCandidates();
        }
    }
    
    private func sendLocalCandidates() {
        guard let session = self.session, let peerConnection = self.currentConnection else {
            return;
        }
        guard session.jid.resource != nil, (session.state == .initiating || session.state == .accepted) else {
            return;
        }
        for candidate in localCandidates {
            session.sendLocalCandidate(candidate, peerConnection: peerConnection);
        }
        self.localCandidates = [];
    }
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {
        
    }
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        
    }
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver) {
        if transceiver.direction == .recvOnly || transceiver.direction == .sendRecv {
            if transceiver.mediaType == .video {
                print("got video transceiver");
                guard let track = transceiver.receiver.track as? RTCVideoTrack else {
                    return;
                }
                self.delegate?.callManager(self, didReceiveRemoteVideoTrack: track)
            }
        }
        if transceiver.direction == .sendOnly || transceiver.direction == .sendRecv {
            if transceiver.mediaType == .video {
                guard let track = transceiver.sender.track as? RTCVideoTrack else {
                    return;
                }
                // FIXME: What to do here?
//                self.delegate?.didAdd(localVideoTrack: track);
            }
        }

    }
    
}

extension CallManager: JingleSessionDelegate {
    
    func session(_ session: JingleManager.Session, setRemoteDescription sdp: SDP) {
        DispatchQueue.main.async {
            print("peer connection:", self.currentConnection, self.currentCall, self.currentCall?.sid, session.sid)
            guard let peerConnection = self.currentConnection, let call = self.currentCall, call.account == session.account && call.sid == session.sid && call.jid == session.jid.bareJid else {
                return;
            }
            call.sessionId = session.id;
            
            for sess in self.establishingSessions {
                if sess.account == session.account && sess.jid == session.jid && sess.sid == session.sid {
                    self.session = sess;
                } else {
                    _ = sess.terminate();
                }
            }
            if call.direction == .outgoing {
                self.sendLocalCandidates();
            }
            self.establishingSessions.removeAll();
            
            self.changeCallState(.connecting);
            
            self.setRemoteDescription(sdp, call: call, peerConnection: peerConnection, session: session, completionHandler: { result in
                switch result {
                case .success(_):
                    break;
                case .failure(let err):
                    print("error setting remote description:", err)
                    self.provider.reportCall(with: call.uuid, endedAt: Date(), reason: .failed);
                }
            })
        }
    }
    
    func sessionTerminated(session: JingleManager.Session) {
        DispatchQueue.main.async {
            guard let call = self.currentCall, call.account == session.account && call.sid == session.sid && call.jid == session.jid.bareJid else {
                return;
            }
            
            let isReporting = self.dispatcher.sync { () -> Bool in
                if self.reportingIncomingCallUUID == call.uuid {
                    self.pendingRemoteEndUUID = call.uuid
                    return true
                }
                return false
            }
            if isReporting {
                return
            }

            if call.direction == .outgoing {
                if let idx = self.establishingSessions.firstIndex(where: { $0.account == session.account && $0.jid == session.jid && $0.sid == session.sid }) {
                    self.establishingSessions.remove(at: idx);
                }
                if self.establishingSessions.isEmpty {
                    let durationSeconds = call.connectedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
                    if call.connectedAt != nil {
                        DBChatHistoryStore.instance.recordCall(
                            account: call.account,
                            with: call.jid,
                            sid: call.sid,
                            direction: .outgoing,
                            isVideo: call.media.contains(.video),
                            successful: true,
                            durationSeconds: durationSeconds,
                            outcome: .completed,
                            timestamp: call.startedAt,
                            markUnread: false
                        )
                    }
                    self.provider.reportCall(with: call.uuid, endedAt: Date(), reason: .remoteEnded);
                    self.reset();
                }
            } else {
                let durationSeconds = call.connectedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
                if call.connectedAt != nil {
                    DBChatHistoryStore.instance.recordCall(
                        account: call.account,
                        with: call.jid,
                        sid: call.sid,
                        direction: .incoming,
                        isVideo: call.media.contains(.video),
                        successful: true,
                        durationSeconds: durationSeconds,
                        outcome: .completed,
                        timestamp: call.startedAt,
                        markUnread: false
                    )
                }
                self.provider.reportCall(with: call.uuid, endedAt: Date(), reason: .remoteEnded);
                self.reset();
            }
        }
    }
    
    func session(_ session: JingleManager.Session, didReceive candidate: RTCIceCandidate) {
        guard let peerConnection = currentConnection else {
            return;
        }
        peerConnection.add(candidate)
    }
    
    
}

extension CallManager: PKPushRegistryDelegate {
    
    func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        let tokenString = pushCredentials.token.map { String(format: "%02.2hhx", $0) }.joined();
        print("PKPush TOKEN:", tokenString)
        PushEventHandler.instance.pushkitDeviceId = tokenString;
    }
    
    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        // need to redesign that.. it is impossible to cancel a call via pushkit..
        if let account = BareJID(payload.dictionaryPayload["account"] as? String) {
            print("voip push for account:", account);
            if let encryped = payload.dictionaryPayload["encrypted"] as? String, let ivStr = payload.dictionaryPayload["iv"] as? String {
                if let key = NotificationEncryptionKeys.key(for: account), let data = Data(base64Encoded: encryped), let iv = Data(base64Encoded: ivStr) {
                    print("got encrypted voip push with known key");
                    let cipher = Cipher.AES_GCM();
                    var decoded = Data();
                    if cipher.decrypt(iv: iv, key: key, encoded: data, auth: nil, output: &decoded) {
                        print("got decrypted voip data:", String(data: decoded, encoding: .utf8) as Any);
                        if let payload = try? JSONDecoder().decode(VoIPPayload.self, from: decoded) {
                            print("decoded voip payload successfully!");
                            if let sender = payload.sender, let client = XmppService.instance.getClient(for: BareJID(account)) {
                                // we require `media` to be present (even empty) in incoming push for jingle session initiation
                                if let media = payload.media {
                                    if JingleManager.instance.isTerminated(account: BareJID(account), sid: payload.sid) {
                                        let uuid = UUID();
                                        let update = CXCallUpdate();
                                        update.remoteHandle = CXHandle(type: .generic, value: sender.bareJid.stringValue);
                                        provider.reportNewIncomingCall(with: uuid, update: update, completion: { error in
                                            if error == nil {
                                                self.provider.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded);
                                            }
                                            completion();
                                        });
                                        return;
                                    }
                                    let session = JingleManager.instance.open(for: client.sessionObject, with: sender, sid: payload.sid, role: .responder, initiationType: .message);
                                    let call = Call(account: BareJID(account), with: sender.bareJid, sid: payload.sid, direction: .incoming, media: media, sessionId: session?.id);
                                    self.reportIncomingCall(call, completionHandler: { result in
                                        switch result {
                                        case .success(_):
                                            break;
                                        case .failure(_):
                                            _ = session?.decline();
                                        }
                                        completion();
                                    });
                                } else {
                                    JingleManager.instance.markTerminated(account: account, sid: payload.sid);
                                    self.endCall(on: account, sid: payload.sid, completionHandler: {
                                        print("ended call");
                                        completion();
                                    })
                                }
                                return;
                            }
                        }
                    }
                }
            }
        }
        
        
        let uuid = UUID();
        let update = CXCallUpdate();
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsHolding = false
        update.remoteHandle = CXHandle(type: .generic, value: "Unknown");
        provider.reportNewIncomingCall(with: uuid, update: update, completion: { error in
            if error == nil {
                self.provider.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded);
            }
            completion();
        })
    }
            
            
    class VoIPPayload: Decodable {
        public var sid: String;
        public var sender: JID?;
        public var media: [Call.Media]?;
        
        required public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self);
            sid = try container.decode(String.self, forKey: .sid)
            sender = try container.decodeIfPresent(JID.self, forKey: .sender);
            let media = try container.decodeIfPresent([String].self, forKey: .media);
            self.media = media?.map({ Call.Media.init(rawValue: $0)! });
            // -- and so on...
        }
        
        public enum CodingKeys: String, CodingKey {
            case sid
            case sender
            case media
        }
    }
}

