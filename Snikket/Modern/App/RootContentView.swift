//
// RootContentView.swift
//
// Root SwiftUI container switching cleanly between Onboarding and the Main Workspace,
// supporting iPad NavigationSplitView, centralized typed sheets, and the dark
// Telegram/FaceTime-style WebRTC/CallKit Call Overlay.
//

import SwiftUI

struct RootContentView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var callModel = CallOverlayModel.shared

    var body: some View {
        @Bindable var bindableRouter = router

        Group {
            if store.hasAccounts {
                mainWorkspace
            } else {
                OnboardingFlowView()
            }
        }
        .sheet(item: $bindableRouter.activeSheet, onDismiss: {
            router.handleSheetDismissed()
        }) { sheet in
            sheetView(for: sheet)
        }
        .fullScreenCover(isPresented: $bindableRouter.activeCallPresented) {
            CallOverlayView(model: callModel)
        }
        .alert("Notice", isPresented: Binding(
            get: { router.activeSheet == nil && router.incomingURLBannerError != nil },
            set: { if !$0 { router.incomingURLBannerError = nil } }
        )) {
            Button("OK", role: .cancel) {
                router.incomingURLBannerError = nil
            }
        } message: {
            Text(router.incomingURLBannerError ?? "")
        }
        .onAppear {
            router.isRegularWidth = (sizeClass == .regular)
        }
        .onChange(of: sizeClass) { _, newSizeClass in
            router.isRegularWidth = (newSizeClass == .regular)
        }
        .onChange(of: store.hasAccounts) { _, hasAccounts in
            if hasAccounts {
                store.maybePresentFirstOpenPermissionsSheet()
            }
        }
        .task {
            callModel.attachToCallManager()
        }
    }

    // MARK: - Main Workspace (Adaptive iPhone TabView + iPad NavigationSplitView)

    @ViewBuilder
    private var mainWorkspace: some View {
        @Bindable var bindableRouter = router

        TabView(selection: $bindableRouter.selectedTab) {
            chatsTabContent
                .tabItem { Label(AppTab.chats.title, systemImage: AppTab.chats.systemImage) }
                .tag(AppTab.chats)
                .badge(store.totalUnreadCount)

            NavigationStack(path: $bindableRouter.contactsPath) {
                ContactsListView()
                    .navigationDestination(for: AppRoute.self) { route in
                        destinationView(for: route)
                    }
            }
            .tabItem { Label(AppTab.contacts.title, systemImage: AppTab.contacts.systemImage) }
            .tag(AppTab.contacts)

            NavigationStack(path: $bindableRouter.settingsPath) {
                SettingsRootView()
                    .navigationDestination(for: AppRoute.self) { route in
                        destinationView(for: route)
                    }
            }
            .tabItem { Label(AppTab.settings.title, systemImage: AppTab.settings.systemImage) }
            .tag(AppTab.settings)
        }
    }

    @ViewBuilder
    private var chatsTabContent: some View {
        @Bindable var bindableRouter = router

        if sizeClass == .regular {
            NavigationSplitView {
                ChatsListView()
            } detail: {
                NavigationStack(path: $bindableRouter.chatsPath) {
                    Group {
                        if let selected = router.splitSelectedChat {
                            ConversationView(key: selected)
                                .id(selected.id)
                        } else {
                            ContentUnavailableView(
                                "Select a Conversation",
                                systemImage: "bubble.left.and.bubble.right",
                                description: Text("Choose a chat from the sidebar or start a new one.")
                            )
                        }
                    }
                    .navigationDestination(for: AppRoute.self) { route in
                        destinationView(for: route)
                    }
                }
            }
        } else {
            NavigationStack(path: $bindableRouter.chatsPath) {
                ChatsListView()
                    .navigationDestination(for: AppRoute.self) { route in
                        destinationView(for: route)
                    }
            }
        }
    }

    @ViewBuilder
    private func destinationView(for route: AppRoute) -> some View {
        switch route {
        case .chat(let key):
            ConversationView(key: key)
        case .chatDetails(let key):
            ChatDetailsView(key: key)
        case .globalSearch:
            GlobalSearchView()
        case .accountDetails(let jid):
            AccountDetailsView(jid: jid)
        case .appearanceSettings:
            AppearanceSettingsView()
        case .notificationsSettings:
            NotificationsSettingsView()
        case .mediaSettings:
            MediaSettingsView()
        case .permissionsSettings:
            PermissionsSettingsView()
        case .advancedSettings:
            AdvancedSettingsView()
        case .omemoFingerprints(let jid):
            OMEMOFingerprintsView(accountJid: jid)
        case .blockedContacts(let jid):
            BlockedContactsView(accountJid: jid)
        case .serverFeatures(let jid):
            ServerFeaturesView(accountJid: jid)
        case .about:
            AboutSnikketView()
        }
    }

    @ViewBuilder
    private func sheetView(for sheet: SheetRoute) -> some View {
        switch sheet {
        case .startChat:
            StartChatSheetView()
        case .inviteFriend:
            InviteFriendSheetView()
        case .permissionsPrompt:
            PermissionsSheetView()
        case .qrScanner(let mode):
            QRScannerSheetView(
                title: mode == .onboardingInvite ? "Scan Invite QR" : "Scan QR Code",
                subtitle: mode == .onboardingInvite
                    ? "Scan a Snikket invite QR code to join a server."
                    : "Scan a contact or group QR code to start chatting."
            ) { code in
                if let parsed = InviteParser.parse(code) {
                    router.route(parsedInvite: parsed, isSignedIn: store.hasAccounts)
                    if case .qrScanner = router.activeSheet {
                        router.dismissSheet()
                    }
                } else {
                    router.dismissSheet()
                    router.incomingURLBannerError = "That QR code is not a valid Snikket invite or XMPP link."
                }
            }
        case .chatDetails(let key):
            NavigationStack {
                ChatDetailsView(key: key)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { router.dismissSheet() }
                        }
                    }
            }
        case .mediaViewer(let payload):
            MediaViewerSheet(payload: payload)
        case .joinGroup(let jid, let password):
            JoinGroupSheetView(jid: jid, password: password)
        case .addContact(let jid, let name, let preauth):
            AddContactSheetView(jid: jid, name: name, preauth: preauth)
        case .addAccount:
            NavigationStack {
                SignInView(isModalAddAccount: true)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { router.dismissSheet() }
                        }
                    }
            }
        }
    }
}
