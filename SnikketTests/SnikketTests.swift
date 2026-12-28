//
// SnikketTests.swift
//
// Swift Testing unit test suite for InviteParser, AppRouter, SnikketTheme,
// and product invariants (zero hardcoded default server domains).
//

import Foundation
import Shared
import Testing
import TigaseSwift
import UIKit
import WebRTC
@testable import Snikket

// MARK: - Mock Invite URL Fetcher

struct MockInviteFetcher: InviteURLFetching {
    let response: InviteHTTPResponse

    func fetchInvite(url: URL) async throws -> InviteHTTPResponse {
        response
    }
}

// MARK: - InviteParser Tests

@Suite("InviteParser")
struct InviteParserTests {
    @Test("Parses plain server domain without defaults")
    func parsesPlainDomain() throws {
        let parsed = try #require(InviteParser.parse("chat.example.org"))
        #expect(parsed == .serverDomain("chat.example.org"))
        #expect(parsed.domain == "chat.example.org")
    }

    @Test("Normalizes uppercase domain and whitespace")
    func normalizesDomain() throws {
        let parsed = try #require(InviteParser.parse("  CHAT.EXAMPLE.ORG  "))
        #expect(parsed == .serverDomain("chat.example.org"))
    }

    @Test("Parses full account handle with optional leading @")
    func parsesAccountHandle() throws {
        let parsed = try #require(InviteParser.parse("@alice@chat.example.org"))
        #expect(parsed == .accountHandle(localPart: "alice", domain: "chat.example.org"))
    }

    @Test("Parses xmpp register URI with preauth token")
    func parsesXmppRegisterURI() throws {
        let parsed = try #require(InviteParser.parse("xmpp:chat.example.org?register;preauth=secret123"))
        #expect(parsed == .xmppURI(
            jid: "chat.example.org",
            localPart: nil,
            domain: "chat.example.org",
            action: .register,
            preauth: "secret123",
            ibr: false,
            name: nil,
            password: nil
        ))
    }

    @Test("Parses xmpp roster invite URI with ibr=y and captures inviter JID")
    func parsesXmppRosterInviteWithIBR() throws {
        let parsed = try #require(InviteParser.parse("xmpp:bob@chat.example.org?roster;preauth=tok99;ibr=y;name=Bob"))
        #expect(parsed == .xmppURI(
            jid: "bob@chat.example.org",
            localPart: "bob",
            domain: "chat.example.org",
            action: .roster,
            preauth: "tok99",
            ibr: true,
            name: "Bob",
            password: nil
        ))
        #expect(parsed.inviterJid == "bob@chat.example.org")
    }

    @Test("Extracts invite link from pasted multi-line share message")
    func parsesPastedShareMessage() throws {
        let pasted = """
        Hey! Join me on Snikket:
        https://invite.example.org/i/abc123def.
        See you there!
        """
        let parsed = try #require(InviteParser.parse(pasted))
        #expect(parsed == .webInviteURL(URL(string: "https://invite.example.org/i/abc123def")!))
    }

    @Test("Resolves HTTPS invite via RFC 8288 Link header")
    func resolvesRFC8288LinkHeader() async throws {
        let fetcher = MockInviteFetcher(response: InviteHTTPResponse(
            statusCode: 200,
            linkHeader: #"<https://example.org/app>; rel="canonical", <xmpp:alice@chat.example.org?roster;preauth=hdr42;ibr=y>; rel="alternate""#,
            bodyString: "<html><body>Invite page</body></html>"
        ))
        let resolved = try await InviteParser.resolveWebInvite(
            URL(string: "https://chat.example.org/i/hdr42")!,
            fetcher: fetcher
        )
        #expect(resolved.domain == "chat.example.org")
        #expect(resolved.inviterJid == "alice@chat.example.org")
    }

    @Test("Falls back to HTML href xmpp: link when Link header is absent")
    func resolvesHTMLFallback() async throws {
        let html = """
        <html><head><link rel="alternate" href="xmpp:chat.example.org?register;preauth=html77&amp;unused=1"></head></html>
        """
        let fetcher = MockInviteFetcher(response: InviteHTTPResponse(
            statusCode: 200,
            linkHeader: nil,
            bodyString: html
        ))
        let resolved = try await InviteParser.resolveWebInvite(
            URL(string: "https://chat.example.org/i/html77")!,
            fetcher: fetcher
        )
        #expect(resolved.domain == "chat.example.org")
    }

    @Test("Rejects empty and invalid inputs", arguments: ["", "   ", "not a domain", "localhost", "@onlyuser", "http://"])
    func rejectsInvalidInputs(input: String) {
        #expect(InviteParser.parse(input) == nil)
    }
}

// MARK: - AppRouter Tests

@Suite("AppRouter")
@MainActor
struct AppRouterTests {
    @Test("Guarded push prevents consecutive duplicate routes")
    func guardedPushPreventsDuplicates() {
        let router = AppRouter()
        let key = ChatKey(account: "alice@example.org", jid: "bob@example.org", kind: .direct)

        router.push(.chat(key), on: .chats)
        router.push(.chat(key), on: .chats)
        #expect(router.chatsPath.count == 1)

        router.push(.chatDetails(key), on: .chats)
        #expect(router.chatsPath.count == 2)

        router.pop(on: .chats)
        #expect(router.chatsPath == [.chat(key)])
    }

    @Test("Regular-width iPad openChat updates splitSelectedChat and clears detail stack")
    func iPadSplitViewOpenChat() {
        let router = AppRouter()
        router.isRegularWidth = true
        let chatA = ChatKey(account: "a@example.org", jid: "b@example.org", kind: .direct)
        let chatB = ChatKey(account: "a@example.org", jid: "c@example.org", kind: .direct)

        router.openChat(chatA)
        router.push(.chatDetails(chatA), on: .chats)
        #expect(router.splitSelectedChat == chatA)
        #expect(router.chatsPath == [.chatDetails(chatA)])

        router.openChat(chatB)
        #expect(router.splitSelectedChat == chatB)
        #expect(router.chatsPath.isEmpty)
        #expect(router.visibleChat == chatB)
    }

    @Test("resetForSignOut clears all navigation, onboarding, and modal state")
    func resetForSignOutClearsEverything() {
        let router = AppRouter()
        let key = ChatKey(account: "alice@example.org", jid: "bob@example.org", kind: .direct)
        router.selectedTab = .settings
        router.push(.chat(key), on: .chats)
        router.push(.advancedSettings, on: .settings)
        router.splitSelectedChat = key
        router.pushOnboarding(.serverPicker)
        router.pendingInvite = PendingInviteContext(domain: "example.org", preauth: "tok", inviterJid: "bob@example.org", suggestedUsername: nil)
        router.presentSheet(.inviteFriend)

        router.resetForSignOut()

        #expect(router.selectedTab == .chats)
        #expect(router.chatsPath.isEmpty)
        #expect(router.contactsPath.isEmpty)
        #expect(router.settingsPath.isEmpty)
        #expect(router.splitSelectedChat == nil)
        #expect(router.onboardingPath.isEmpty)
        #expect(router.pendingInvite == nil)
        #expect(router.activeSheet == nil)
        #expect(!router.isChatVisible(account: "alice@example.org", jid: "bob@example.org"))
    }

    @Test("Routes signed-out xmpp invite directly into createAccount with inviter context")
    func routesSignedOutInviteToCreateAccount() throws {
        let router = AppRouter()
        let invite = try #require(InviteParser.parse("xmpp:bob@chat.example.org?roster;preauth=abc;ibr=y"))

        router.route(parsedInvite: invite, isSignedIn: false)

        #expect(router.onboardingPath == [
            .createAccount(domain: "chat.example.org", preauth: "abc", inviterJid: "bob@chat.example.org", suggestedUsername: nil)
        ])
        #expect(router.pendingInvite?.inviterJid == "bob@chat.example.org")
    }

    @Test("Replacing an active sheet queues the next sheet until onDismiss fires")
    func sheetReplacementQueuesUntilDismissed() {
        let router = AppRouter()
        router.presentSheet(.startChat)
        #expect(router.activeSheet == .startChat)
        #expect(router.pendingSheet == nil)

        // Transitioning from New Chat -> Scan QR Code must dismiss the first sheet first
        router.presentSheet(.qrScanner(.addContactOrJoin))
        #expect(router.activeSheet == nil)
        #expect(router.pendingSheet == .qrScanner(.addContactOrJoin))

        // Once UIKit finishes dismissing, onDismiss promotes the queued QR scanner sheet
        router.handleSheetDismissed()
        #expect(router.activeSheet == .qrScanner(.addContactOrJoin))
        #expect(router.pendingSheet == nil)

        // dismissSheet clears both active and any queued sheet
        router.presentSheet(.inviteFriend)
        #expect(router.pendingSheet == .inviteFriend)
        router.dismissSheet()
        #expect(router.activeSheet == nil)
        #expect(router.pendingSheet == nil)
    }
}

// MARK: - OnboardingAuthError Tests

@Suite("OnboardingAuthError")
struct OnboardingAuthErrorTests {
    @Test("Surfaces exact XMPP server registration error message before friendly fallback")
    func surfacesExactRegistrationError() {
        let err = OnboardingAuthError.fromRegistrationFailure(
            condition: .not_acceptable,
            serverText: "Username must be at least 4 characters long."
        )
        #expect(err == .serverError(exactMessage: "Username must be at least 4 characters long."))
        #expect(err.errorDescription == "Username must be at least 4 characters long.")
    }

    @Test("Falls back to friendly text when server omits error text or sends generic placeholder")
    func fallsBackToFriendlyError() {
        let conflict = OnboardingAuthError.fromRegistrationFailure(condition: .conflict, serverText: nil)
        #expect(conflict == .friendly("That username is already taken on this server."))

        let generic = OnboardingAuthError.fromRegistrationFailure(
            condition: .feature_not_implemented,
            serverText: "Unsuccessful registration attempt"
        )
        #expect(generic == .friendly("This server requires an invite link or does not allow new registrations."))
    }
}

// MARK: - InviteLinkBuilder Tests

@Suite("InviteLinkBuilder")
struct InviteLinkBuilderTests {
    @Test("Builds roster+ibr invite URI carrying logged-in user's server and handle")
    func buildsInviteURIWithServerAndHandle() throws {
        let uri = InviteLinkBuilder.contactInviteURI(
            jid: "alex@chat.example.org",
            displayName: "Alex Rivera",
            includeIBR: true
        )
        let parsed = try #require(InviteParser.parse(uri))
        #expect(parsed.domain == "chat.example.org")
        #expect(parsed.inviterJid == "alex@chat.example.org")
        if case .xmppURI(_, _, _, let action, _, let ibr, let name, _) = parsed {
            #expect(action == .roster)
            #expect(ibr == true)
            #expect(name == "Alex Rivera")
        } else {
            Issue.record("Expected xmppURI")
        }
    }

    @Test("Builds contact-only QR URI when includeIBR is false")
    func buildsContactOnlyURI() throws {
        let uri = InviteLinkBuilder.contactInviteURI(
            jid: "alex@chat.example.org",
            displayName: nil,
            includeIBR: false
        )
        #expect(uri == "xmpp:alex@chat.example.org?roster")
    }

    @Test("Share message round-trips back through InviteParser")
    func shareMessageRoundTrips() throws {
        let link = "https://chat.example.org/i/token42"
        let msg = InviteLinkBuilder.shareMessage(displayName: "Alex", serverDomain: "chat.example.org", inviteLink: link)
        let parsed = try #require(InviteParser.parse(msg))
        #expect(parsed == .webInviteURL(URL(string: link)!))
    }
}

// MARK: - SnikketStore Filter & Pinning Tests

@Suite("SnikketStore Filtering")
@MainActor
struct SnikketStoreFilterTests {
    @Test("Filters unread, groups, archived and keeps pinned chats first")
    func filtersAndSortsChats() {
        let store = SnikketStore()
        let me = "user@example.org"
        let c1 = ChatKey(account: me, jid: "one@example.org", kind: .direct)
        let c2 = ChatKey(account: me, jid: "team@groups.example.org", kind: .room)
        let c3 = ChatKey(account: me, jid: "old@example.org", kind: .direct)

        store.chats = [
            ChatSummary(key: c1, title: "One", subtitle: "Hi", timestamp: Date(timeIntervalSince1970: 100), unreadCount: 0, presence: .online, isMuted: false, isPinned: false, isArchived: false, isTyping: false, lastOutgoing: false, lastDeliveryFailed: false),
            ChatSummary(key: c2, title: "Team", subtitle: "Update", timestamp: Date(timeIntervalSince1970: 200), unreadCount: 3, presence: .offline, isMuted: false, isPinned: false, isArchived: false, isTyping: false, lastOutgoing: false, lastDeliveryFailed: false),
            ChatSummary(key: c3, title: "Old", subtitle: "Bye", timestamp: Date(timeIntervalSince1970: 300), unreadCount: 0, presence: .offline, isMuted: false, isPinned: false, isArchived: true, isTyping: false, lastOutgoing: false, lastDeliveryFailed: false),
        ]

        store.activeFilter = .all
        #expect(store.filteredChats.map(\.key) == [c2, c1])

        store.activeFilter = .unread
        #expect(store.filteredChats.map(\.key) == [c2])

        store.activeFilter = .groups
        #expect(store.filteredChats.map(\.key) == [c2])

        store.activeFilter = .archived
        #expect(store.filteredChats.map(\.key) == [c3])
    }
}

// MARK: - Design System Tests

@Suite("SnikketTheme")
struct SnikketThemeTests {
    @Test("Generates clean initials for display names and JIDs")
    func generatesInitials() {
        #expect(SnikketTheme.initials(for: "Alice Smith") == "AS")
        #expect(SnikketTheme.initials(for: "bob@example.org") == "BO")
        #expect(SnikketTheme.initials(for: "maria_garcia") == "MG")
        #expect(SnikketTheme.initials(for: "") == "?")
    }
}

// MARK: - WebRTC ICE Server & PeerConnection Tests

private final class LoopbackPeerConnectionDelegate: NSObject, RTCPeerConnectionDelegate {
    var onCandidate: ((RTCIceCandidate) -> Void)?
    var onIceState: ((RTCIceConnectionState) -> Void)?

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        onIceState?(newState)
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        onCandidate?(candidate)
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

@Suite("WebRTC ICE & Jingle SDP Loopback")
struct WebRTCICEServerTests {
    @Test("Parses XEP-0215 STUN/TURN XML into RFC 7064/7065 ICE servers and creates RTCPeerConnection")
    func parsesXEP0215ServicesAndCreatesPeerConnection() throws {
        func makeServiceElement(type: String, host: String, port: String, transport: String, username: String? = nil, password: String? = nil) -> Element {
            let el = Element(name: "service")
            el.setAttribute("type", value: type)
            el.setAttribute("host", value: host)
            el.setAttribute("port", value: port)
            el.setAttribute("transport", value: transport)
            if let username { el.setAttribute("username", value: username) }
            if let password { el.setAttribute("password", value: password) }
            return el
        }

        let elements = [
            makeServiceElement(type: "stun", host: "example.org", port: "3478", transport: "udp"),
            makeServiceElement(type: "stun", host: "example.org", port: "3478", transport: "tcp"),
            makeServiceElement(type: "turn", host: "example.org", port: "3478", transport: "udp", username: "u", password: "p"),
            makeServiceElement(type: "turn", host: "example.org", port: "3478", transport: "tcp", username: "u", password: "p"),
            makeServiceElement(type: "turns", host: "example.org", port: "5349", transport: "tcp", username: "u", password: "p"),
        ]

        let servers = elements.compactMap { ExternalServiceDiscoveryModule.Service.parse($0)?.rtcIceServer() }
        let urls = servers.flatMap(\.urlStrings)

        #expect(urls.contains("stun:example.org:3478"))
        #expect(!urls.contains(where: { $0.hasPrefix("stun:") && $0.contains("?transport=") }))
        #expect(urls.contains("turn:example.org:3478?transport=udp"))
        #expect(urls.contains("turn:example.org:3478?transport=tcp"))
        #expect(urls.contains("turns:example.org:5349?transport=tcp"))

        let delegate = LoopbackPeerConnectionDelegate()
        let pc = VideoCallController.initiatePeerConnection(iceServers: servers, withDelegate: delegate)
        #expect(pc != nil)
        pc?.close()
    }

    @Test("Falls back cleanly if a malformed STUN transport URI is passed")
    func fallsBackOnMalformedSTUNURI() {
        let delegate = LoopbackPeerConnectionDelegate()
        let badServers = [
            RTCIceServer(urlStrings: ["stun:example.org:3478?transport=udp"]),
        ]
        let pc = VideoCallController.initiatePeerConnection(iceServers: badServers, withDelegate: delegate)
        #expect(pc != nil)
        pc?.close()
    }

    @Test("Full 2-peer WebRTC Offer -> Jingle SDP -> Answer -> ICE candidate loopback reaches stable signaling")
    func twoPeerWebRTCJingleSDPLoopback() async throws {
        let initDelegate = LoopbackPeerConnectionDelegate()
        let respDelegate = LoopbackPeerConnectionDelegate()

        let initiator = try #require(VideoCallController.initiatePeerConnection(iceServers: [], withDelegate: initDelegate))
        let responder = try #require(VideoCallController.initiatePeerConnection(iceServers: [], withDelegate: respDelegate))
        defer {
            initiator.close()
            responder.close()
        }

        // Attach audio tracks exactly as CallManager.initiateWebRTC does
        let initAudio = VideoCallController.peerConnectionFactory.audioTrack(withTrackId: "audio-init")
        let respAudio = VideoCallController.peerConnectionFactory.audioTrack(withTrackId: "audio-resp")
        initiator.add(initAudio, streamIds: ["RTCmS"])
        responder.add(respAudio, streamIds: ["RTCmS"])

        // Forward ICE candidates through TigaseSwift's Jingle candidate serializer/deserializer
        initDelegate.onCandidate = { candidate in
            if let jingleCand = Jingle.Transport.ICEUDPTransport.Candidate(fromSDP: candidate.sdp) {
                let reconstructed = RTCIceCandidate(sdp: jingleCand.toSDP(), sdpMLineIndex: candidate.sdpMLineIndex, sdpMid: candidate.sdpMid)
                responder.add(reconstructed) { _ in }
            }
        }
        respDelegate.onCandidate = { candidate in
            if let jingleCand = Jingle.Transport.ICEUDPTransport.Candidate(fromSDP: candidate.sdp) {
                let reconstructed = RTCIceCandidate(sdp: jingleCand.toSDP(), sdpMLineIndex: candidate.sdpMLineIndex, sdpMid: candidate.sdpMid)
                initiator.add(reconstructed) { _ in }
            }
        }

        // 1. Initiator creates Offer -> SDP.parse -> setLocalDescription -> Jingle wire SDP
        let rawOffer: RTCSessionDescription = try await withCheckedThrowingContinuation { cont in
            initiator.offer(for: VideoCallController.defaultCallConstraints) { desc, err in
                if let err { cont.resume(throwing: err) }
                else if let desc { cont.resume(returning: desc) }
                else { cont.resume(throwing: NSError(domain: "WebRTCTest", code: 1)) }
            }
        }

        let (parsedOffer, offerSid) = try #require(SDP.parse(sdpString: rawOffer.sdp, creator: .initiator))
        let localOfferSDP = RTCSessionDescription(type: .offer, sdp: parsedOffer.toString(withSid: offerSid))
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            initiator.setLocalDescription(localOfferSDP) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }

        // 2. Responder receives Jingle contents -> builds SDP via SDP(contents:bundle:) -> setRemoteDescription(.offer)
        let responderWebrtcSid = String(UInt64.random(in: 100_000...999_999_999))
        let wireOffer = SDP(contents: parsedOffer.contents, bundle: parsedOffer.bundle)
        let remoteOfferSDP = RTCSessionDescription(type: .offer, sdp: wireOffer.toString(withSid: responderWebrtcSid))
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            responder.setRemoteDescription(remoteOfferSDP) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }

        // 3. Responder creates Answer -> setLocalDescription -> SDP.parse -> Jingle wire SDP
        let rawAnswer: RTCSessionDescription = try await withCheckedThrowingContinuation { cont in
            responder.answer(for: VideoCallController.defaultCallConstraints) { desc, err in
                if let err { cont.resume(throwing: err) }
                else if let desc { cont.resume(returning: desc) }
                else { cont.resume(throwing: NSError(domain: "WebRTCTest", code: 2)) }
            }
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            responder.setLocalDescription(rawAnswer) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }

        let (parsedAnswer, _) = try #require(SDP.parse(sdpString: rawAnswer.sdp, creator: .responder))
        let wireAnswer = SDP(contents: parsedAnswer.contents, bundle: parsedAnswer.bundle)
        let remoteAnswerSDP = RTCSessionDescription(type: .answer, sdp: wireAnswer.toString(withSid: offerSid))

        // 4. Initiator applies Responder's Jingle Answer -> stable!
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            initiator.setRemoteDescription(remoteAnswerSDP) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }

        #expect(initiator.signalingState == .stable)
        #expect(responder.signalingState == .stable)
    }
}

// MARK: - Concurrency & Deadlock Stress Tests

@Suite("Concurrency & Deadlock Prevention")
struct ConcurrencyDeadlockTests {
    @Test("Burst NotificationCenter posts from background serial queue never deadlock SnikketStore or AppDelegate")
    @MainActor
    func notificationBurstDoesNotDeadlock() async {
        let store = SnikketStore.shared
        store.start()

        let bgQueue = DispatchQueue(label: "test.snikket.deadlock.stress")
        let key = ChatKey(account: "a@example.invalid", jid: "b@example.invalid", kind: .direct)
        AppRouter.shared.markChatVisible(key)

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    bgQueue.async {
                        for _ in 0..<80 {
                            NotificationCenter.default.post(name: DBChatStore.CHAT_UPDATED, object: nil)
                            NotificationCenter.default.post(name: DBChatHistoryStore.MESSAGE_NEW, object: nil)
                            NotificationCenter.default.post(name: AccountManager.ACCOUNT_CHANGED, object: nil)
                            _ = AppDelegate.isChatVisible(account: "a@example.invalid", with: "b@example.invalid")
                        }
                        cont.resume()
                    }
                }
            }
            group.addTask { @MainActor in
                for _ in 0..<25 {
                    store.refreshChats()
                    store.refreshAccounts()
                    await Task.yield()
                }
            }
        }

        #expect(AppDelegate.isChatVisible(account: "a@example.invalid", with: "b@example.invalid"))
        AppRouter.shared.markChatVisible(nil)
    }
}

// MARK: - Attachment Download & AES-GCM Interop Tests

@Suite("Attachment Download & AES-GCM Interop")
struct AttachmentDownloadInteropTests {
    private func makeTestPNGData() throws -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        let image = renderer.image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        return try #require(image.pngData())
    }

    @Test("Parses XEP-0454 aesgcm:// URLs with both 12-byte and 16-byte IVs")
    func parsesAesGcmURLs() throws {
        let iv12 = String(repeating: "ab", count: 12)
        let iv16 = String(repeating: "cd", count: 16)
        let key32 = String(repeating: "ef", count: 32)

        let url12 = try #require(URL(string: "aesgcm://share.example.org/u/photo.jpg#\(iv12)\(key32)"))
        let parsed12 = try #require(DownloadManager.parseAesGcmURL(url12))
        #expect(parsed12.httpsURL.absoluteString == "https://share.example.org/u/photo.jpg")
        #expect(parsed12.iv.count == 12)
        #expect(parsed12.key.count == 32)

        let url16 = try #require(URL(string: "aesgcm://share.example.org/u/photo.jpg#\(iv16)\(key32)"))
        let parsed16 = try #require(DownloadManager.parseAesGcmURL(url16))
        #expect(parsed16.httpsURL.absoluteString == "https://share.example.org/u/photo.jpg")
        #expect(parsed16.iv.count == 16)
        #expect(parsed16.key.count == 32)

        // Reject missing/invalid/odd-length fragments
        #expect(DownloadManager.parseAesGcmURL(try #require(URL(string: "aesgcm://share.example.org/u/photo.jpg"))) == nil)
        #expect(DownloadManager.parseAesGcmURL(try #require(URL(string: "aesgcm://share.example.org/u/photo.jpg#zzzz"))) == nil)
        #expect(DownloadManager.parseAesGcmURL(try #require(URL(string: "https://share.example.org/u/photo.jpg#\(iv12)\(key32)"))) == nil)
    }

    @Test("Round-trips AES-256-GCM encrypted image with 12-byte and 16-byte IVs and rejects tampered auth tag")
    func aesGcmFileRoundTrip() throws {
        let pngData = try makeTestPNGData()
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("snikket-aesgcm-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let plainURL = tmpDir.appendingPathComponent("plain.png")
        try pngData.write(to: plainURL)

        for ivLength in [12, 16] {
            let iv = Data((0..<ivLength).map { UInt8($0 + 1) })
            let key = Data((0..<32).map { UInt8($0 + 33) })

            let encryptedConsumer = try #require(Cipher.TempFileConsumer())
            let encProvider = Cipher.FileDataProvider(inputStream: try #require(InputStream(url: plainURL)))
            let cipher = Cipher.AES_GCM()
            let tag = cipher.encrypt(iv: iv, key: key, provider: encProvider, consumer: encryptedConsumer)
            _ = encryptedConsumer.consume(data: tag)
            encryptedConsumer.close()

            let encSize = try #require(try encryptedConsumer.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            #expect(encSize == pngData.count + 16)

            let decConsumer = try #require(Cipher.TempFileConsumer())
            let decProvider = Cipher.FileDataProvider(inputStream: try #require(InputStream(url: encryptedConsumer.url)), fileSize: encSize, hasAuthTag: true)
            let ok = cipher.decrypt(iv: iv, key: key, provider: decProvider, consumer: decConsumer)
            decConsumer.close()
            #expect(ok)

            let decryptedData = try Data(contentsOf: decConsumer.url)
            #expect(decryptedData == pngData)
            #expect(UIImage(data: decryptedData) != nil)

            // Tampered ciphertext must fail authentication
            var tampered = try Data(contentsOf: encryptedConsumer.url)
            tampered[0] ^= 0xFF
            let tamperedURL = tmpDir.appendingPathComponent("tampered-\(ivLength).bin")
            try tampered.write(to: tamperedURL)

            let badConsumer = try #require(Cipher.TempFileConsumer())
            let badProvider = Cipher.FileDataProvider(inputStream: try #require(InputStream(url: tamperedURL)), fileSize: tampered.count, hasAuthTag: true)
            let badOK = cipher.decrypt(iv: iv, key: key, provider: badProvider, consumer: badConsumer)
            badConsumer.close()
            #expect(!badOK)
        }
    }

    @Test("Detects real image MIME type and extension even when server returns application/octet-stream")
    func detectsImageMetadataFromOctetStream() throws {
        let pngData = try makeTestPNGData()
        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("blob-\(UUID().uuidString)")
        try pngData.write(to: tmpFile)
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let metadata = DownloadManager.detectMediaMetadata(
            fileURL: tmpFile,
            suggestedFilename: "upload_blob",
            serverMimeType: "application/octet-stream",
            sourceURL: URL(string: "https://share.example.org/abc/upload_blob")
        )
        #expect(metadata.mimeType == "image/png")
        #expect(metadata.filename.hasSuffix(".png"))
    }

    @Test("Infers filename and MIME type from aesgcm:// URLs with key fragments")
    func infersMetadataFromAesGcmURLs() {
        let keyHex = String(repeating: "11", count: 44)
        let photoURL = "aesgcm://share.example.org/abc/IMG_20261227.jpg#\(keyHex)"
        #expect(DownloadManager.inferFilename(filename: nil, urlString: photoURL) == "IMG_20261227.jpg")
        #expect(DownloadManager.inferMimeType(mimeType: nil, filename: nil, urlString: photoURL) == "image/jpeg")

        let voiceURL = "aesgcm://share.example.org/abc/voice_note.m4a#\(keyHex)"
        #expect(DownloadManager.inferMimeType(mimeType: "application/octet-stream", filename: nil, urlString: voiceURL)?.hasPrefix("audio/") == true)
    }

    @Test("Recognizes both OOB attachments and bare aesgcm:// OMEMO URLs as attachments")
    func classifiesAttachmentMessages() {
        let keyHex = String(repeating: "22", count: 44)
        let oobMsg = Message()
        oobMsg.body = "https://share.example.org/abc/photo.jpg"
        oobMsg.oob = "https://share.example.org/abc/photo.jpg"
        #expect(MessageEventHandler.itemType(fromMessage: oobMsg) == .attachment)

        let bareAesGcmMsg = Message()
        bareAesGcmMsg.body = "aesgcm://share.example.org/abc/photo.jpg#\(keyHex)"
        #expect(MessageEventHandler.itemType(fromMessage: bareAesGcmMsg) == .attachment)

        let plainTextMsg = Message()
        plainTextMsg.body = "hello world"
        #expect(MessageEventHandler.itemType(fromMessage: plainTextMsg) == .message)
    }

    @Test("DownloadStore safely stores, retrieves, and overwrites attachments by ID")
    func downloadStoreStoresAndOverwrites() throws {
        let id = "test-attachment-\(UUID().uuidString)"
        let tmpA = FileManager.default.temporaryDirectory.appendingPathComponent("a-\(UUID().uuidString).png")
        let tmpB = FileManager.default.temporaryDirectory.appendingPathComponent("b-\(UUID().uuidString).png")
        let pngData = try makeTestPNGData()
        try Data("bad".utf8).write(to: tmpA)
        try pngData.write(to: tmpB)
        defer {
            DownloadStore.instance.deleteFile(for: id)
            try? FileManager.default.removeItem(at: tmpA)
            try? FileManager.default.removeItem(at: tmpB)
        }

        _ = DownloadStore.instance.store(tmpA, filename: "first.bin", with: id)
        _ = DownloadStore.instance.store(tmpB, filename: "photo.png", with: id)
        let stored = try #require(DownloadStore.instance.url(for: id))
        #expect(stored.lastPathComponent == "photo.png")
        #expect(UIImage(contentsOfFile: stored.path) != nil)
    }
}

// MARK: - Opt-In Live Server Smoke Test (configured via .env.local)

@Suite("Jingle Signaling, ICE Candidates & Call History")
struct JingleCallReliabilityTests {

    @Test("Round-trips JMI ringing, retract(cancel), reject(decline/busy), finish")
    func jmiActionRoundTrip() throws {
        let actions: [Jingle.MessageInitiationAction] = [
            .ringing(id: "sid-ring"),
            .retract(id: "sid-ret", reason: .cancel),
            .reject(id: "sid-rej", reason: .decline),
            .reject(id: "sid-busy", reason: .busy),
            .finish(id: "sid-fin", reason: .success),
        ]

        for action in actions {
            let msg = Message()
            msg.jingleMessageInitiationAction = action
            let parsed = try #require(msg.jingleMessageInitiationAction)
            #expect(parsed.id == action.id)
            switch (action, parsed) {
            case (.ringing, .ringing):
                break
            case (.retract(_, let r1), .retract(_, let r2)):
                #expect(r1 == r2)
            case (.reject(_, let r1), .reject(_, let r2)):
                #expect(r1 == r2)
            case (.finish(_, let r1), .finish(_, let r2)):
                #expect(r1 == r2)
            default:
                Issue.record("Action mismatch: \(action) vs \(parsed)")
            }
        }
    }

    @Test("Parses RTCIceCandidate SDP without a= prefix, alphanumeric foundation, and missing generation")
    func iceCandidateSdpParsing() throws {
        let rawNoPrefix = "candidate:abc123 1 udp 2122260223 192.168.1.10 54321 typ host"
        let c1 = try #require(Jingle.Transport.ICEUDPTransport.Candidate(fromSDP: rawNoPrefix))
        #expect(c1.foundation == "abc123")
        #expect(c1.generation == 0)
        #expect(c1.port == 54321)

        let rawWithPrefix = "a=candidate:987654 1 UDP 1686052607 203.0.113.5 40000 typ srflx raddr 192.168.1.10 rport 54321 generation 2"
        let c2 = try #require(Jingle.Transport.ICEUDPTransport.Candidate(fromSDP: rawWithPrefix))
        #expect(c2.foundation == "987654")
        #expect(c2.type == .srflx)
        #expect(c2.relAddr == "192.168.1.10")
        #expect(c2.relPort == 54321)
        #expect(c2.generation == 2)

        // Round-trip through XML preserves rel-addr and rel-port
        let xml = c2.toElement()
        let c2RoundTrip = try #require(Jingle.Transport.ICEUDPTransport.Candidate(from: xml))
        #expect(c2RoundTrip.relAddr == "192.168.1.10")
        #expect(c2RoundTrip.relPort == 54321)
        #expect(c2RoundTrip.foundation == "987654")
    }

    @Test("Detects stale delayed call proposals and formats call history summaries")
    func staleProposalAndCallHistoryFormatting() {
        let now = Date()
        #expect(JingleManager.isStaleProposal(delay: nil, now: now) == false)
        #expect(JingleManager.isStaleProposal(delay: now.addingTimeInterval(-10), now: now) == false)
        #expect(JingleManager.isStaleProposal(delay: now.addingTimeInterval(-60), now: now) == true)

        let missed = ChatCallAppendix(isVideo: false, successful: false, durationSeconds: 0, outcome: .missed)
        #expect(missed.summaryText(isOutgoing: false) == "Missed voice call")
        #expect(missed.summaryText(isOutgoing: true) == "No answer")

        let completed = ChatCallAppendix(isVideo: true, successful: true, durationSeconds: 135, outcome: .completed)
        #expect(completed.summaryText(isOutgoing: true) == "Video call · 2:15")
    }
}

@Suite("Live XMPP Server E2E (opt-in)")
struct LiveXMPPIntegrationTests {
    private static var hasCredentials: Bool {
        let env = ProcessInfo.processInfo.environment
        return !(env["SNIKKET_E2E_JID_1"] ?? "").isEmpty && !(env["SNIKKET_E2E_PASS_1"] ?? "").isEmpty
    }

    @Test("Connects live test account against configured XMPP server", .enabled(if: hasCredentials))
    func liveConnectAndAuth() async throws {
        let env = ProcessInfo.processInfo.environment
        let jidStr = try #require(env["SNIKKET_E2E_JID_1"])
        let password = try #require(env["SNIKKET_E2E_PASS_1"])
        let jid = BareJID(jidStr)

        let validator = XMPPSignInValidator()
        _ = try await validator.validate(jid: jid, password: password) { _, respond in
            respond(false)
        }
    }
}
