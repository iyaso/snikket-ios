//
// JingleManager
//
// Siskin IM
// Copyright (C) 2019 "Tigase, Inc." <office@tigase.com>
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

import Foundation
import TigaseSwift
import WebRTC

class JingleManager: JingleSessionManager, XmppServiceEventHandler {
    
    static let instance = JingleManager();
    static let staleProposeThreshold: TimeInterval = 45.0;
    private static let terminatedSidTTL: TimeInterval = 24 * 60 * 60;
    
    let connectionFactory: RTCPeerConnectionFactory;

    let events: [Event] = [
        JingleModule.JingleEvent.TYPE,
        PresenceModule.ContactPresenceChanged.TYPE,
        JingleModule.JingleMessageInitiationEvent.TYPE,
        MessageCarbonsModule.CarbonReceivedEvent.TYPE,
        SessionEstablishmentModule.SessionEstablishmentSuccessEvent.TYPE,
        StreamManagementModule.ResumedEvent.TYPE
    ];
    
    fileprivate var connections: [Session] = [];
    private var terminatedSids: [String: Date] = [:];
    private var pendingDelayedProposals: [String: DispatchWorkItem] = [:];
    private let stateLock = NSLock();
    
    let dispatcher = QueueDispatcher(label: "jingleEventHandler");
    
    init() {
        RTCPeerConnectionFactory.initialize();
        connectionFactory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                                     decoderFactory: RTCDefaultVideoDecoderFactory());
    }

    private func sidKey(account: BareJID, sid: String) -> String {
        return "\(account.stringValue)|\(sid)"
    }

    func markTerminated(account: BareJID, sid: String) {
        let key = sidKey(account: account, sid: sid)
        stateLock.lock()
        let now = Date()
        terminatedSids[key] = now
        if let pending = pendingDelayedProposals.removeValue(forKey: key) {
            pending.cancel()
        }
        if terminatedSids.count > 256 {
            terminatedSids = terminatedSids.filter { now.timeIntervalSince($0.value) < Self.terminatedSidTTL }
        }
        stateLock.unlock()
    }

    func isTerminated(account: BareJID, sid: String) -> Bool {
        let key = sidKey(account: account, sid: sid)
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let date = terminatedSids[key] else {
            return false
        }
        if Date().timeIntervalSince(date) >= Self.terminatedSidTTL {
            terminatedSids.removeValue(forKey: key)
            return false
        }
        return true
    }

    static func isStaleProposal(delay: Date?, now: Date = Date(), threshold: TimeInterval = staleProposeThreshold) -> Bool {
        guard let delay = delay else {
            return false
        }
        return now.timeIntervalSince(delay) > threshold
    }
    
    func activeSessionSid(for account: BareJID, with jid: JID) -> String? {
        return session(for: account, with: jid, sid: nil)?.sid;
    }
    
    func session(for account: BareJID, with jid: JID, sid: String?) -> Session? {
        return dispatcher.sync {
            if let sid = sid {
                return connections.first(where: { (sess) -> Bool in
                    return sess.account == account && sess.sid == sid && sess.jid.bareJid == jid.bareJid
                })
            }
            return connections.first(where: { (sess) -> Bool in
                return sess.account == account && (sess.jid == jid || (sess.jid.resource == nil && sess.jid.bareJid == jid.bareJid))
            })
        }
    }
    
    func open(for sessionObject: SessionObject, with jid: JID, sid: String, role: Jingle.Content.Creator, initiationType: JingleSessionInitiationType) -> Session? {
        return dispatcher.sync {
            guard session(for: sessionObject.userBareJid!, with: jid, sid: sid) == nil else {
                return nil;
            }
            let session = Session(sessionObject: sessionObject, jid: jid, sid: sid, role: role, initiationType: initiationType);
            self.connections.append(session);
            return session;
        }
    }
    
    func close(for account: BareJID, with jid: JID, sid: String) -> Session? {
        return dispatcher.sync {
            guard let idx = self.connections.firstIndex(where: { sess -> Bool in
                return sess.sid == sid && sess.account == account && sess.jid.bareJid == jid.bareJid;
            }) else {
                return nil;
            }
            let session = self.connections.remove(at: idx);
            return session;
        }
    }
    
    func close(session: Session) {
        _ = self.close(for: session.account, with: session.jid, sid: session.sid);
    }
    
    func handle(event: Event) {
        dispatcher.async {
            switch event {
            case let e as JingleModule.JingleEvent:
                switch e.action! {
                case .sessionInitiate:
                    self.sessionInitiated(event: e);
                case .sessionAccept:
                    self.sessionAccepted(event: e);
                case .transportInfo:
                    self.transportInfo(event: e);
                case .sessionTerminate:
                    self.sessionTerminated(event: e);
                default:
                    break;
                }
            case let e as PresenceModule.ContactPresenceChanged:
                if e.availabilityChanged && (e.presence.type ?? .available) == .unavailable, let account = e.sessionObject.userBareJid, let from = e.presence.from {
                    // Only tear down unaccepted direct-IQ sessions for the exact disconnected resource.
                    // Never kill an already-accepted WebRTC call on a transient XMPP presence flap.
                    let toClose = self.connections.filter({ (session) in
                        return session.account == account && session.jid == from && session.initiationType == .iq && session.state != .accepted;
                    });
                    toClose.forEach({ (session) in
                        session.terminated();
                    })
                }
            case let e as JingleModule.JingleMessageInitiationEvent:
                self.handleJingleMessageAction(
                    account: e.sessionObject.userBareJid!,
                    sessionObject: e.sessionObject,
                    from: e.jid,
                    action: e.action!,
                    delay: e.delay,
                    messageId: e.messageId,
                    isCarbonSent: false
                );
            case let e as MessageCarbonsModule.CarbonReceivedEvent:
                guard let account = e.sessionObject.userBareJid,
                      let action = e.message.jingleMessageInitiationAction,
                      let from = e.message.from else {
                    return;
                }
                let isCarbonSent = (e.action == .sent)
                let peerJid = isCarbonSent ? (e.message.to ?? from) : from
                self.handleJingleMessageAction(
                    account: account,
                    sessionObject: e.sessionObject,
                    from: isCarbonSent ? JID(account) : peerJid,
                    action: action,
                    delay: e.message.delay?.stamp,
                    messageId: e.message.id,
                    isCarbonSent: isCarbonSent,
                    carbonPeer: peerJid.bareJid
                );
            case let e as SessionEstablishmentModule.SessionEstablishmentSuccessEvent:
                if CallManager.isAvailable {
                    CallManager.instance?.connectionEstablished(for: e.sessionObject.userBareJid!);
                }
            case let e as StreamManagementModule.ResumedEvent:
                if CallManager.isAvailable {
                    CallManager.instance?.connectionEstablished(for: e.sessionObject.userBareJid!);
                }
            default:
                break;
            }
        }
    }

    private func handleJingleMessageAction(
        account: BareJID,
        sessionObject: SessionObject,
        from: JID,
        action: Jingle.MessageInitiationAction,
        delay: Date?,
        messageId: String?,
        isCarbonSent: Bool,
        carbonPeer: BareJID? = nil
    ) {
        let peerBare = carbonPeer ?? from.bareJid
        switch action {
        case .propose(let id, let descriptions):
            guard !isCarbonSent && from.bareJid != account else {
                return;
            }
            let media = descriptions.compactMap({ Call.Media.from(string: $0.media) });
            let isVideo = media.contains(.video)
            let eventTimestamp = delay ?? Date()

            // Never ring for stale delayed offline proposals or already-terminated sessions.
            if Self.isStaleProposal(delay: delay) || self.isTerminated(account: account, sid: id) {
                self.markTerminated(account: account, sid: id)
                DBChatHistoryStore.instance.recordCall(
                    account: account,
                    with: from.bareJid,
                    sid: id,
                    direction: .incoming,
                    isVideo: isVideo,
                    successful: false,
                    durationSeconds: 0,
                    outcome: .missed,
                    timestamp: eventTimestamp,
                    markUnread: true
                )
                return;
            }

            guard CallManager.isAvailable, self.session(for: account, with: from, sid: id) == nil else {
                return;
            }
            if let pushModule: SiskinPushNotificationsModule = XmppService.instance.getClient(for: account)?.modulesManager.getModule(SiskinPushNotificationsModule.ID), pushModule.isEnabled && pushModule.isSupported(extension: TigasePushNotificationsModule.Jingle.self) {
                return;
            }

            if delay != nil {
                // Short coalescing barrier for recently-delayed proposals so an immediately following
                // <retract/> / <reject/> / <accept/> cancels it before CallKit ever rings.
                let key = sidKey(account: account, sid: id)
                stateLock.lock()
                if pendingDelayedProposals[key] != nil {
                    stateLock.unlock()
                    return
                }
                let workItem = DispatchWorkItem { [weak self] in
                    guard let self = self else { return }
                    self.dispatcher.async {
                        self.stateLock.lock()
                        let stillPending = self.pendingDelayedProposals.removeValue(forKey: key) != nil
                        self.stateLock.unlock()
                        guard stillPending, !self.isTerminated(account: account, sid: id) else {
                            return
                        }
                        self.presentIncomingProposal(account: account, sessionObject: sessionObject, from: from, sid: id, media: media, timestamp: eventTimestamp)
                    }
                }
                pendingDelayedProposals[key] = workItem
                stateLock.unlock()
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.4, execute: workItem)
                return;
            }

            presentIncomingProposal(account: account, sessionObject: sessionObject, from: from, sid: id, media: media, timestamp: eventTimestamp)

        case .ringing(let id):
            if CallManager.isAvailable && from.bareJid != account {
                CallManager.instance?.remoteRinging(account: account, sid: id);
            }

        case .retract(let id, _):
            self.markTerminated(account: account, sid: id)
            let hadSession = self.session(for: account, with: JID(peerBare), sid: id) != nil
            self.sessionTerminated(account: account, sid: id)
            if !isCarbonSent && from.bareJid != account {
                DBChatHistoryStore.instance.recordCall(
                    account: account,
                    with: peerBare,
                    sid: id,
                    direction: .incoming,
                    isVideo: false,
                    successful: false,
                    durationSeconds: 0,
                    outcome: .missed,
                    timestamp: delay ?? Date(),
                    markUnread: true
                )
            } else if hadSession {
                DBChatHistoryStore.instance.recordCall(
                    account: account,
                    with: peerBare,
                    sid: id,
                    direction: .outgoing,
                    isVideo: false,
                    successful: false,
                    durationSeconds: 0,
                    outcome: .cancelled,
                    timestamp: delay ?? Date(),
                    markUnread: false
                )
            }

        case .accept(let id):
            self.markTerminated(account: account, sid: id)
            // Another of our own devices accepted this incoming call.
            // Never terminate our own session if WE already accepted it locally.
            self.sessionTerminatedIfNotAccepted(account: account, sid: id);
            DBChatHistoryStore.instance.recordCall(
                account: account,
                with: peerBare,
                sid: id,
                direction: .incoming,
                isVideo: false,
                successful: true,
                durationSeconds: 0,
                outcome: .answeredElsewhere,
                timestamp: delay ?? Date(),
                markUnread: false
            )

        case .reject(let id, let reason):
            self.markTerminated(account: account, sid: id)
            let existing = self.session(for: account, with: JID(peerBare), sid: id)
            if let existing = existing {
                let outcome: ChatCallAppendix.Outcome = (reason == .busy || existing.role == .initiator) ? .declined : .missed
                DBChatHistoryStore.instance.recordCall(
                    account: account,
                    with: existing.jid.bareJid,
                    sid: id,
                    direction: existing.role == .initiator ? .outgoing : .incoming,
                    isVideo: false,
                    successful: false,
                    durationSeconds: 0,
                    outcome: outcome,
                    timestamp: delay ?? Date(),
                    markUnread: existing.role == .responder && !isCarbonSent
                )
            }
            self.sessionTerminated(account: account, sid: id);

        case .finish(let id, let reason):
            self.markTerminated(account: account, sid: id)
            if let existing = self.session(for: account, with: JID(peerBare), sid: id) {
                let outcome: ChatCallAppendix.Outcome = (reason == .decline || reason == .busy) ? .declined : (reason == .cancel ? .cancelled : .completed)
                if existing.state != .accepted {
                    DBChatHistoryStore.instance.recordCall(
                        account: account,
                        with: existing.jid.bareJid,
                        sid: id,
                        direction: existing.role == .initiator ? .outgoing : .incoming,
                        isVideo: false,
                        successful: false,
                        durationSeconds: 0,
                        outcome: outcome,
                        timestamp: delay ?? Date(),
                        markUnread: existing.role == .responder && !isCarbonSent
                    )
                }
            }
            self.sessionTerminated(account: account, sid: id);

        case .proceed(let id):
            // Another of our resources accepted this incoming call (e.g. sent carbon).
            // Never terminate if WE already accepted this session locally.
            if isCarbonSent || from.bareJid == account {
                self.markTerminated(account: account, sid: id)
                self.sessionTerminatedIfNotAccepted(account: account, sid: id);
                return;
            }
            guard CallManager.isAvailable, let session = self.session(for: account, with: from, sid: id) else {
                return;
            }
            session.accepted(by: from);
            let call = Call(account: account, with: from.bareJid, sid: id, direction: .incoming, media: [], sessionId: session.id);
            CallManager.instance?.acceptedOutgoingCall(call, by: from, completionHandler: { result in
                switch result {
                case .success(_):
                    break;
                case .failure(_):
                    self.sessionTerminated(account: account, with: from, sid: id);
                }
            });
        }
    }

    private func presentIncomingProposal(account: BareJID, sessionObject: SessionObject, from: JID, sid: String, media: [Call.Media], timestamp: Date) {
        guard CallManager.isAvailable, !isTerminated(account: account, sid: sid), self.session(for: account, with: from, sid: sid) == nil else {
            return
        }
        guard let session = self.open(for: sessionObject, with: from, sid: sid, role: .responder, initiationType: .message) else {
            return
        }
        let call = Call(account: account, with: from.bareJid, sid: sid, direction: .incoming, media: media, sessionId: session.id);
        CallManager.instance?.reportIncomingCall(call, session: session, completionHandler: { result in
            switch result {
            case .success(_):
                if let rosterModule: RosterModule = XmppService.instance.getClient(for: account)?.modulesManager.getModule(RosterModule.ID),
                   rosterModule.rosterStore.get(for: JID(from.bareJid)) != nil {
                    session.sendRinging();
                }
            case .failure(let error):
                let isBusy = (error as? ErrorCondition) == .conflict
                session.decline(reason: isBusy ? .busy : .decline);
                DBChatHistoryStore.instance.recordCall(
                    account: account,
                    with: from.bareJid,
                    sid: sid,
                    direction: .incoming,
                    isVideo: media.contains(.video),
                    successful: false,
                    durationSeconds: 0,
                    outcome: .missed,
                    timestamp: timestamp,
                    markUnread: true
                )
            }
        });
    }
    
    enum ContentType {
        case audio
        case video
        case filetransfer
    }
    
    func support(for jid: JID, on account: BareJID) -> Set<ContentType> {
        guard let client = XmppService.instance.getClient(forJid: account), let presenceModule: PresenceModule = client.modulesManager.getModule(PresenceModule.ID) else {
            return [];
        }
        
        var features: [String] = [];
        
        if jid.resource == nil {
            presenceModule.presenceStore.getPresences(for: jid.bareJid)?.values.filter({ (p) -> Bool in
                return (p.type ?? .available) == .available;
            }).forEach({ (p) in
                guard let node = p.capsNode, let f = XmppService.instance.dbCapsCache.getFeatures(for: node) else {
                    return;
                }
                features.append(contentsOf: f);
            })
        } else {
            guard let p = presenceModule.presenceStore.getPresence(for: jid), (p.type ?? .available) == .available, let node = p.capsNode, let f = XmppService.instance.dbCapsCache.getFeatures(for: node) else {
                return [];
            }
            features.append(contentsOf: f);
        }
        
        var support: [ContentType] = [];
        
        guard features.contains("urn:xmpp:jingle:1") && features.contains("urn:xmpp:jingle:transports:ice-udp:1") && features.contains("urn:xmpp:jingle:apps:dtls:0") && features.contains("urn:xmpp:jingle:apps:rtp:1") else {
            return Set(support);
        }
        
        if features.contains("urn:xmpp:jingle:apps:rtp:audio") {
            support.append(.audio);
        }
        
        if features.contains("urn:xmpp:jingle:apps:rtp:video") {
            support.append(.video);
        }
        
        if features.contains("urn:xmpp:jingle:apps:file-transfer:3") {
            support.append(.filetransfer);
        }
        
        return Set(support);
    }
    
    fileprivate func sessionInitiated(event e: JingleModule.JingleEvent) {
        guard CallManager.isAvailable, let content = e.contents.first, let _ = content.description as? Jingle.RTP.Description else {
            return;
        }

        if let session = session(for: e.sessionObject.userBareJid!, with: e.jid, sid: e.sid) {
            session.accepted(sdpAnswer: SDP(contents: e.contents, bundle: e.bundle));
        } else {
            guard !isTerminated(account: e.sessionObject.userBareJid!, sid: e.sid) else {
                return;
            }
            guard let session = open(for: e.sessionObject, with: e.jid, sid: e.sid, role: .responder, initiationType: .iq) else {
                return;
            }
            
            let media = e.contents.map({ $0.description?.media }).compactMap({ Call.Media.from(string: $0) });
            let call = Call(account: e.sessionObject.userBareJid!, with: e.jid.bareJid, sid: e.sid, direction: .incoming, media: media, sessionId: session.id);

            session.initiated(remoteDescription: SDP(contents: e.contents, bundle: e.bundle));
            CallManager.instance?.reportIncomingCall(call, session: session, completionHandler: { result in
                switch result {
                case .success(_):
                    break;
                case .failure(_):
                    _ = session.terminate();
                }
            })
        }
    }
    
    fileprivate func sessionAccepted(event e: JingleModule.JingleEvent) {
        guard let session = session(for: e.sessionObject.userBareJid!, with: e.jid, sid: e.sid) else {
            return;
        }
        
        session.accepted(sdpAnswer: SDP(contents: e.contents, bundle: e.bundle));
    }
    
    fileprivate func sessionTerminated(event e: JingleModule.JingleEvent) {
        markTerminated(account: e.sessionObject.userBareJid!, sid: e.sid);
        sessionTerminated(account: e.sessionObject.userBareJid!, with: e.jid, sid: e.sid);
    }

    private func sessionTerminated(account: BareJID, sid: String) {
        let toTerminate = dispatcher.sync(execute: {
            return connections.filter({ (sess) -> Bool in
                return sess.account == account && sess.sid == sid;
            });
        });
        for session in toTerminate {
            session.terminated();
        }
    }

    private func sessionTerminatedIfNotAccepted(account: BareJID, sid: String) {
        let toTerminate = dispatcher.sync(execute: {
            return connections.filter({ (sess) -> Bool in
                return sess.account == account && sess.sid == sid && sess.state != .accepted;
            });
        });
        for session in toTerminate {
            session.terminated();
        }
    }

    private func sessionTerminated(account: BareJID, with jid: JID, sid: String) {
        guard let session = session(for: account, with: jid, sid: sid) else {
            return;
        }
        session.terminated();
    }
    
    fileprivate func transportInfo(event e: JingleModule.JingleEvent) {
        print("processing transport info");
        guard let session = self.session(for: e.sessionObject.userBareJid!, with: e.jid, sid: e.sid) else {
            return;
        }
        
        e.contents.forEach { (content) in
            content.transports.forEach({ (trans) in
                if let transport = trans as? Jingle.Transport.ICEUDPTransport {
                    transport.candidates.forEach({ (candidate) in
                        session.addCandidate(candidate, for: content.name);
                    })
                }
            })
        }
    }
    
}

extension JingleManager {

    func session(forCall call: Call) -> Session? {
        guard let sessionId = call.sessionId else {
            return nil;
        }
        return dispatcher.sync {
            return self.connections.first(where: { $0.id == sessionId });
        }
    }
        
}
