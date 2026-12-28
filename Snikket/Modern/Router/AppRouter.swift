//
// AppRouter.swift
//
// Centralized, guarded, typed navigation router for SwiftUI NavigationStack,
// iPad NavigationSplitView, deep links, notification taps, and clean sign-out resets.
//

import Foundation
import Observation
import os
import SwiftUI

enum ChatKind: String, Hashable, Sendable, Codable {
    case direct
    case room
    case channel
}

struct ChatKey: Hashable, Sendable, Identifiable, Codable {
    let account: String
    let jid: String
    let kind: ChatKind

    var id: String { "\(account)|\(jid)" }
}

enum AppTab: String, Hashable, CaseIterable, Sendable {
    case chats
    case contacts
    case settings

    var title: String {
        switch self {
        case .chats: return "Chats"
        case .contacts: return "Contacts"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .chats: return "bubble.left.and.bubble.right.fill"
        case .contacts: return "person.2.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

enum AppRoute: Hashable, Sendable {
    case chat(ChatKey)
    case chatDetails(ChatKey)
    case globalSearch
    case accountDetails(String)
    case appearanceSettings
    case notificationsSettings
    case mediaSettings
    case permissionsSettings
    case advancedSettings
    case omemoFingerprints(String)
    case blockedContacts(String)
    case serverFeatures(String)
    case about
}

enum OnboardingStep: Hashable, Sendable {
    case serverPicker
    case createAccount(domain: String, preauth: String?, inviterJid: String?, suggestedUsername: String?)
    case signIn(prefilledHandle: String?, serverDomain: String?)
}

enum QRScanMode: Hashable, Sendable {
    case onboardingInvite
    case addContactOrJoin
}

struct MediaViewerPayload: Hashable, Identifiable, Sendable {
    let id: Int
    let title: String
    let subtitle: String?
    let localURL: URL?
    let remoteURL: URL?
    let mimeType: String?
    let chatKey: ChatKey?

    init(
        id: Int,
        title: String,
        subtitle: String?,
        localURL: URL?,
        remoteURL: URL?,
        mimeType: String?,
        chatKey: ChatKey? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.localURL = localURL
        self.remoteURL = remoteURL
        self.mimeType = mimeType
        self.chatKey = chatKey
    }
}

enum SheetRoute: Identifiable, Hashable, Sendable {
    case startChat
    case inviteFriend
    case permissionsPrompt
    case qrScanner(QRScanMode)
    case chatDetails(ChatKey)
    case mediaViewer(MediaViewerPayload)
    case joinGroup(jid: String?, password: String?)
    case addContact(jid: String?, name: String?, preauth: String?)
    case addAccount

    var id: String {
        switch self {
        case .startChat: return "startChat"
        case .inviteFriend: return "inviteFriend"
        case .permissionsPrompt: return "permissionsPrompt"
        case .qrScanner(let mode): return "qrScanner-\(mode)"
        case .chatDetails(let key): return "chatDetails-\(key.id)"
        case .mediaViewer(let payload): return "mediaViewer-\(payload.id)"
        case .joinGroup(let jid, _): return "joinGroup-\(jid ?? "new")"
        case .addContact(let jid, _, _): return "addContact-\(jid ?? "new")"
        case .addAccount: return "addAccount"
        }
    }
}

struct PendingInviteContext: Equatable, Hashable, Sendable {
    let domain: String
    let preauth: String?
    let inviterJid: String?
    let suggestedUsername: String?
}

@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()

    // MARK: - Main Tab & Stack State
    var selectedTab: AppTab = .chats
    var chatsPath: [AppRoute] = []
    var contactsPath: [AppRoute] = []
    var settingsPath: [AppRoute] = []

    /// Selected chat on regular-width (iPad) NavigationSplitView
    var splitSelectedChat: ChatKey?

    /// Mirrors the root window's horizontal size class so modal sheets,
    /// deep links, and notification taps route accurately on iPad.
    var isRegularWidth: Bool = false

    // MARK: - Onboarding Stack State
    var onboardingPath: [OnboardingStep] = []
    var pendingInvite: PendingInviteContext?
    var incomingURLBannerError: String?

    // MARK: - Modal Presentation
    var activeSheet: SheetRoute?
    private(set) var pendingSheet: SheetRoute?
    var activeCallPresented: Bool = false

    /// Thread-safe mirror of `visibleChat` so background queues (e.g. NotificationManager)
    /// can check chat visibility without ever calling `DispatchQueue.main.sync`.
    private nonisolated static let visibleChatLock = OSAllocatedUnfairLock<ChatKey?>(initialState: nil)

    /// Tracks the currently visible chat for notification suppression
    private(set) var visibleChat: ChatKey? {
        didSet {
            if self === Self.shared {
                let current = visibleChat
                Self.visibleChatLock.withLock { $0 = current }
            }
        }
    }

    init() {}

    // MARK: - Guarded Navigation Operations

    func path(for tab: AppTab) -> [AppRoute] {
        switch tab {
        case .chats: return chatsPath
        case .contacts: return contactsPath
        case .settings: return settingsPath
        }
    }

    func push(_ route: AppRoute, on tab: AppTab? = nil) {
        let targetTab = tab ?? selectedTab
        switch targetTab {
        case .chats:
            guard chatsPath.last != route else { return }
            chatsPath.append(route)
        case .contacts:
            guard contactsPath.last != route else { return }
            contactsPath.append(route)
        case .settings:
            guard settingsPath.last != route else { return }
            settingsPath.append(route)
        }
        if case .chat(let key) = route {
            visibleChat = key
        }
    }

    func pop(on tab: AppTab? = nil) {
        let targetTab = tab ?? selectedTab
        switch targetTab {
        case .chats:
            guard !chatsPath.isEmpty else { return }
            chatsPath.removeLast()
        case .contacts:
            guard !contactsPath.isEmpty else { return }
            contactsPath.removeLast()
        case .settings:
            guard !settingsPath.isEmpty else { return }
            settingsPath.removeLast()
        }
        syncVisibleChat()
    }

    func popToRoot(on tab: AppTab? = nil) {
        let targetTab = tab ?? selectedTab
        switch targetTab {
        case .chats:
            chatsPath.removeAll()
        case .contacts:
            contactsPath.removeAll()
        case .settings:
            settingsPath.removeAll()
        }
        syncVisibleChat()
    }

    func pushOnboarding(_ step: OnboardingStep) {
        guard onboardingPath.last != step else { return }
        onboardingPath.append(step)
    }

    func popOnboarding() {
        guard !onboardingPath.isEmpty else { return }
        onboardingPath.removeLast()
    }

    func openChat(_ key: ChatKey, isRegularWidth explicitRegularWidth: Bool? = nil) {
        let useSplit = explicitRegularWidth ?? isRegularWidth
        pendingSheet = nil
        activeSheet = nil
        selectedTab = .chats
        if useSplit {
            chatsPath.removeAll()
            splitSelectedChat = key
            visibleChat = key
        } else {
            if chatsPath.last == .chat(key) {
                visibleChat = key
                return
            }
            // Replace any other open chat at top of stack cleanly
            chatsPath = [.chat(key)]
            visibleChat = key
        }
    }

    func markChatVisible(_ key: ChatKey?) {
        visibleChat = key
    }

    func isChatVisible(account: String?, jid: String?) -> Bool {
        Self.isChatVisibleThreadSafe(account: account, jid: jid)
    }

    nonisolated static func isChatVisibleThreadSafe(account: String?, jid: String?) -> Bool {
        guard let account, let jid else { return false }
        let current = visibleChatLock.withLock { $0 }
        guard let current else { return false }
        return current.account.caseInsensitiveCompare(account) == .orderedSame
            && current.jid.caseInsensitiveCompare(jid) == .orderedSame
    }

    func presentSheet(_ sheet: SheetRoute) {
        if let current = activeSheet {
            if current == sheet { return }
            // Wait for UIKit's current modal dismissal to complete before presenting
            // the replacement sheet so iOS/iPadOS never locks up mid-transition.
            pendingSheet = sheet
            activeSheet = nil
        } else {
            pendingSheet = nil
            activeSheet = sheet
        }
    }

    func handleSheetDismissed() {
        guard activeSheet == nil, let next = pendingSheet else { return }
        pendingSheet = nil
        activeSheet = next
    }

    func dismissSheet() {
        pendingSheet = nil
        activeSheet = nil
    }

    /// Cleanly resets ALL onboarding, stack, modal, and selection state on sign-out.
    func resetForSignOut() {
        selectedTab = .chats
        chatsPath.removeAll()
        contactsPath.removeAll()
        settingsPath.removeAll()
        splitSelectedChat = nil
        onboardingPath.removeAll()
        pendingInvite = nil
        incomingURLBannerError = nil
        pendingSheet = nil
        activeSheet = nil
        activeCallPresented = false
        visibleChat = nil
    }

    // MARK: - Deep Links & Notifications

    func handleNotificationTap(account: String, sender: String) {
        let key = SnikketStore.shared.resolveChatKey(account: account, jid: sender)
        openChat(key)
    }

    func handleIncomingURL(_ url: URL) {
        guard let parsed = InviteParser.parse(url.absoluteString) else {
            return
        }
        route(parsedInvite: parsed, isSignedIn: SnikketStore.shared.hasAccounts)
    }

    func route(parsedInvite: ParsedInvite, isSignedIn: Bool) {
        switch parsedInvite {
        case .serverDomain(let domain):
            if !isSignedIn {
                pushOnboarding(.createAccount(domain: domain, preauth: nil, inviterJid: nil, suggestedUsername: nil))
            }

        case .accountHandle(let localPart, let domain):
            let handle = "\(localPart)@\(domain)"
            if !isSignedIn {
                pushOnboarding(.signIn(prefilledHandle: handle, serverDomain: domain))
            } else {
                presentSheet(.addContact(jid: handle, name: nil, preauth: nil))
            }

        case .xmppURI(let jid, let localPart, let domain, let action, let preauth, let ibr, let name, let password):
            if !isSignedIn {
                let inviter = (action == .roster && localPart != nil) ? jid : nil
                let suggestedUser = (action == .register) ? localPart : nil
                if action == .register || ibr || preauth != nil {
                    pendingInvite = PendingInviteContext(
                        domain: domain,
                        preauth: preauth,
                        inviterJid: inviter,
                        suggestedUsername: suggestedUser
                    )
                    pushOnboarding(.createAccount(
                        domain: domain,
                        preauth: preauth,
                        inviterJid: inviter,
                        suggestedUsername: suggestedUser
                    ))
                } else {
                    pushOnboarding(.signIn(prefilledHandle: localPart != nil ? jid : nil, serverDomain: domain))
                }
            } else {
                switch action {
                case .join:
                    presentSheet(.joinGroup(jid: jid, password: password))
                case .message:
                    if let account = SnikketStore.shared.primaryAccountJid {
                        let key = SnikketStore.shared.openOrCreateDirectChat(account: account, jid: jid)
                        openChat(key)
                    }
                case .register:
                    pendingInvite = PendingInviteContext(
                        domain: domain,
                        preauth: preauth,
                        inviterJid: nil,
                        suggestedUsername: localPart
                    )
                    presentSheet(.addAccount)
                case .roster, .none:
                    presentSheet(.addContact(jid: jid, name: name, preauth: preauth))
                }
            }

        case .webInviteURL(let webURL):
            Task {
                do {
                    let resolved = try await InviteParser.resolveWebInvite(webURL)
                    self.route(parsedInvite: resolved, isSignedIn: SnikketStore.shared.hasAccounts)
                } catch {
                    self.incomingURLBannerError = error.localizedDescription
                }
            }
        }
    }

    private func syncVisibleChat() {
        if case .chat(let key) = chatsPath.last {
            visibleChat = key
        } else if let split = splitSelectedChat {
            visibleChat = split
        } else {
            visibleChat = nil
        }
    }
}
