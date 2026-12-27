//
// SnikketTests.swift
//
// Swift Testing unit test suite for InviteParser, AppRouter, SnikketTheme,
// and product invariants (zero hardcoded default server domains).
//

import Foundation
import Testing
import TigaseSwift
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
        #expect(AppRouter.isChatVisibleThreadSafe(account: "a@example.org", jid: "c@example.org"))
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

private final class DummyPeerConnectionDelegate: NSObject, RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

@Suite("WebRTC ICE & PeerConnection")
struct WebRTCICEServerTests {
    @Test("Creates RTCPeerConnection with RFC 7064 STUN and RFC 7065 TURN servers")
    func createsPeerConnectionWithValidSTUNAndTURN() {
        let delegate = DummyPeerConnectionDelegate()
        let servers = [
            RTCIceServer(urlStrings: ["stun:example.org:3478"]),
            RTCIceServer(urlStrings: ["turn:example.org:3478?transport=udp"], username: "u", credential: "p", tlsCertPolicy: .insecureNoCheck),
            RTCIceServer(urlStrings: ["turn:example.org:3478?transport=tcp"], username: "u", credential: "p", tlsCertPolicy: .insecureNoCheck),
        ]
        let pc = VideoCallController.initiatePeerConnection(iceServers: servers, withDelegate: delegate)
        #expect(pc != nil)
        pc?.close()
    }

    @Test("Falls back cleanly if a malformed STUN transport URI is passed")
    func fallsBackOnMalformedSTUNURI() {
        let delegate = DummyPeerConnectionDelegate()
        let badServers = [
            RTCIceServer(urlStrings: ["stun:example.org:3478?transport=udp"]),
        ]
        let pc = VideoCallController.initiatePeerConnection(iceServers: badServers, withDelegate: delegate)
        #expect(pc != nil)
        pc?.close()
    }
}
