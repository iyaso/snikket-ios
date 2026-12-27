//
// SnikketApp.swift
//
// Modern SwiftUI App lifecycle entry point (iOS 17+ / iOS 26+ Liquid Glass / iOS 27 UIScene)
// bridging the existing TigaseSwift + WebRTC + CallKit AppDelegate cleanly.
//

import SwiftUI

@main
struct SnikketApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    @State private var store = SnikketStore.shared
    @State private var router = AppRouter.shared

    var body: some Scene {
        WindowGroup {
            RootContentView()
                .environment(store)
                .environment(router)
                .preferredColorScheme(store.appearance.colorScheme)
                .tint(SnikketTheme.accent)
                .onOpenURL { url in
                    router.handleIncomingURL(url)
                }
                .task {
                    store.start()
                    #if DEBUG && targetEnvironment(simulator)
                    applySimulatorLaunchScreenIfRequested()
                    #endif
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                XmppService.instance.applicationState = .active
                store.refreshAll()
                Task { await store.refreshPermissions() }
            case .background:
                XmppService.instance.applicationState = .inactive
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    private func applySimulatorLaunchScreenIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "--preview-screen"), idx + 1 < args.count else { return }
        switch args[idx + 1] {
        case "welcome":
            store.isPreviewDataActive = true
            store.accounts = []
            router.resetForSignOut()
        case "server-picker":
            store.isPreviewDataActive = true
            store.accounts = []
            router.resetForSignOut()
            router.onboardingPath = [.serverPicker]
        case "sign-in":
            store.isPreviewDataActive = true
            store.accounts = []
            router.resetForSignOut()
            router.onboardingPath = [.signIn(prefilledHandle: nil, serverDomain: nil)]
        case "permissions":
            store.isPreviewDataActive = true
            router.presentSheet(.permissionsPrompt)
        case "qr-scanner":
            router.presentSheet(.qrScanner(.onboardingInvite))
        case "chats":
            seedPreviewWorkspace()
        case "conversation":
            let key = seedPreviewWorkspace()
            router.openChat(key)
        case "search":
            seedPreviewWorkspace()
            router.push(.globalSearch, on: .chats)
        case "settings":
            seedPreviewWorkspace()
            router.selectedTab = .settings
        case "invite":
            seedPreviewWorkspace()
            router.presentSheet(.inviteFriend)
        case "call":
            seedPreviewWorkspace()
            CallOverlayModel.shared.peerName = "Sam Rivera"
            CallOverlayModel.shared.peerJid = "sam@example.invalid"
            CallOverlayModel.shared.accountJid = "alex@example.invalid"
            CallOverlayModel.shared.isVideoCall = false
            CallOverlayModel.shared.isConnected = true
            CallOverlayModel.shared.connectedAt = Date().addingTimeInterval(-84)
            CallOverlayModel.shared.statusText = "Connected"
            router.activeCallPresented = true
        default:
            break
        }
    }

    @discardableResult
    @MainActor
    private func seedPreviewWorkspace() -> ChatKey {
        store.isPreviewDataActive = true
        store.hasSeenPermissionsSheet = true
        let me = "alex@example.invalid"
        let samKey = ChatKey(account: me, jid: "sam@example.invalid", kind: .direct)
        let teamKey = ChatKey(account: me, jid: "design@groups.example.invalid", kind: .room)
        let mayaKey = ChatKey(account: me, jid: "maya@example.invalid", kind: .direct)

        store.accounts = [
            AccountSnapshot(jid: me, displayName: "Alex", domain: "example.invalid", isActive: true, connection: .connected, lastError: nil)
        ]
        store.chats = [
            ChatSummary(key: samKey, title: "Sam Rivera", subtitle: "Just landed! Grabbing coffee now", timestamp: Date().addingTimeInterval(-120), unreadCount: 2, presence: .online, isMuted: false, isPinned: true, isArchived: false, isTyping: false, lastOutgoing: false, lastDeliveryFailed: false),
            ChatSummary(key: teamKey, title: "Design Circle", subtitle: "Maya: New Liquid Glass mockups look super crisp", timestamp: Date().addingTimeInterval(-1400), unreadCount: 5, presence: .offline, isMuted: false, isPinned: false, isArchived: false, isTyping: false, lastOutgoing: false, lastDeliveryFailed: false),
            ChatSummary(key: mayaKey, title: "Maya Chen", subtitle: "See you at 4pm!", timestamp: Date().addingTimeInterval(-8600), unreadCount: 0, presence: .away, isMuted: true, isPinned: false, isArchived: false, isTyping: false, lastOutgoing: true, lastDeliveryFailed: false),
        ]
        store.contacts = [
            ContactSummary(account: me, jid: "sam@example.invalid", displayName: "Sam Rivera", presence: .online, statusMessage: "At the café"),
            ContactSummary(account: me, jid: "maya@example.invalid", displayName: "Maya Chen", presence: .away, statusMessage: nil),
        ]
        store.totalUnreadCount = 7
        store.messagesByChat[samKey.id] = [
            MessageItem(id: 1, account: me, jid: samKey.jid, timestamp: Date().addingTimeInterval(-900), isOutgoing: false, isError: false, isUnread: false, isUnsent: false, isDelivered: true, isRead: true, isEncrypted: true, senderName: nil, errorDescription: nil, content: .text("Hey! Did you get a chance to check out the new Snikket iOS build?"), replyPreview: nil, reactions: ["❤️": 1]),
            MessageItem(id: 2, account: me, jid: samKey.jid, timestamp: Date().addingTimeInterval(-780), isOutgoing: true, isError: false, isUnread: false, isUnsent: false, isDelivered: true, isRead: true, isEncrypted: true, senderName: nil, errorDescription: nil, content: .text("Yes! The SwiftUI bubbles, swipe-to-reply, and Liquid Glass surfaces feel super fast."), replyPreview: "Hey! Did you get a chance to check out the new Snikket iOS build?", reactions: ["👍": 1]),
            MessageItem(id: 3, account: me, jid: samKey.jid, timestamp: Date().addingTimeInterval(-300), isOutgoing: false, isError: false, isUnread: true, isUnsent: false, isDelivered: true, isRead: false, isEncrypted: true, senderName: nil, errorDescription: nil, content: .text("Just landed! Grabbing coffee now"), replyPreview: nil, reactions: [:]),
            MessageItem(id: 4, account: me, jid: samKey.jid, timestamp: Date().addingTimeInterval(-120), isOutgoing: false, isError: false, isUnread: true, isUnsent: false, isDelivered: true, isRead: false, isEncrypted: true, senderName: nil, errorDescription: nil, content: .location(latitude: 37.7749, longitude: -122.4194, label: "Coffee Shop"), replyPreview: nil, reactions: [:]),
        ]
        return samKey
    }
    #endif
}
