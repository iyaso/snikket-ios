//
// SettingsViews.swift
//
// Modern Apple-native Settings suite:
// Account management & Sign Out, Invite Friend, Appearance, Notifications,
// Media, Live Permissions Dashboard with iOS Settings deep-link,
// collapsed Advanced section (hiding encryption/server jargon from everyday UI),
// and App-Store-compliant About screen (NO in-app binary self-updater).
//

import AVFoundation
import Photos
import SwiftUI
import TigaseSwift
import TigaseSwiftOMEMO
import UIKit

struct SettingsRootView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router

    @State private var showAdvanced = false

    var body: some View {
        List {
            Section {
                ForEach(store.accounts) { account in
                    NavigationLink(value: AppRoute.accountDetails(account.jid)) {
                        HStack(spacing: 14) {
                            AvatarBadgeView(
                                displayName: account.displayName,
                                seed: account.jid,
                                image: store.avatarImage(account: account.jid, jid: account.jid),
                                presence: account.connection == .connected ? .online : .offline,
                                size: 52
                            )
                            VStack(alignment: .leading, spacing: 3) {
                                Text(account.displayName)
                                    .font(.headline)
                                Text(account.jid)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(account.connection.color)
                                        .frame(width: 7, height: 7)
                                    Text(account.connection.label)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Button {
                    router.presentSheet(.inviteFriend)
                } label: {
                    Label("Invite a Friend", systemImage: "qrcode")
                        .font(.body.weight(.medium))
                }

                Button {
                    router.presentSheet(.addAccount)
                } label: {
                    Label("Add Another Account", systemImage: "person.badge.plus")
                }
            } header: {
                Text("Account")
            }

            Section("Preferences") {
                NavigationLink(value: AppRoute.appearanceSettings) {
                    LabeledContent {
                        Text(store.appearance.label)
                    } label: {
                        Label("Appearance", systemImage: "paintbrush.fill")
                    }
                }

                NavigationLink(value: AppRoute.notificationsSettings) {
                    LabeledContent {
                        Text(store.permissions.notifications.rawValue)
                            .foregroundStyle(store.permissions.notifications.color)
                    } label: {
                        Label("Notifications", systemImage: "bell.badge.fill")
                    }
                }

                NavigationLink(value: AppRoute.mediaSettings) {
                    Label("Media & Downloads", systemImage: "photo.on.rectangle.angled")
                }

                NavigationLink(value: AppRoute.permissionsSettings) {
                    Label("Permissions", systemImage: "hand.raised.fill")
                }
            }

            Section {
                DisclosureGroup(isExpanded: $showAdvanced) {
                    if let primary = store.primaryAccountJid {
                        NavigationLink(value: AppRoute.omemoFingerprints(primary)) {
                            Label("Encryption Keys (OMEMO)", systemImage: "lock.shield")
                        }
                        NavigationLink(value: AppRoute.blockedContacts(primary)) {
                            Label("Blocked Contacts", systemImage: "nosign")
                        }
                        NavigationLink(value: AppRoute.serverFeatures(primary)) {
                            Label("Server Capabilities", systemImage: "server.rack")
                        }
                    }
                    NavigationLink(value: AppRoute.advancedSettings) {
                        Label("Messaging & Sync Options", systemImage: "slider.horizontal.3")
                    }
                } label: {
                    Label("Advanced", systemImage: "wrench.and.screwdriver")
                }
            } footer: {
                Text("End-to-end encryption is managed automatically for your conversations.")
            }

            Section {
                NavigationLink(value: AppRoute.about) {
                    LabeledContent {
                        Text(AppVersionInfo.shortVersion)
                    } label: {
                        Label("About Snikket", systemImage: "info.circle")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Settings")
        .task {
            await store.refreshPermissions()
        }
    }
}

// MARK: - Account Details & Sign Out

struct AccountDetailsView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let jid: String

    @State private var displayName: String = ""
    @State private var confirmSignOut = false
    @State private var savedBanner = false

    private var account: AccountSnapshot? {
        store.accounts.first(where: { $0.jid == jid })
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    AvatarBadgeView(
                        displayName: account?.displayName ?? jid,
                        seed: jid,
                        image: store.avatarImage(account: jid, jid: jid),
                        presence: account?.connection == .connected ? .online : .offline,
                        size: 62
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(account?.displayName ?? jid).font(.title3.bold())
                        Text(jid).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Profile") {
                TextField("Display Name", text: $displayName)
                Button("Save Display Name") {
                    let clean = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let bare = BareJID(jid)
                    AccountSettings.displayName(bare).set(string: clean.isEmpty ? nil : clean)
                    if let acc = AccountManager.getAccount(for: bare) {
                        acc.nickname = clean.isEmpty ? nil : clean
                        AccountManager.save(account: acc)
                    }
                    store.refreshAccounts()
                    savedBanner = true
                }
                if savedBanner {
                    Label("Display name saved", systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(SnikketTheme.onlineGreen)
                }
            }

            Section {
                Button("Sign Out", role: .destructive) {
                    confirmSignOut = true
                }
                .accessibilityIdentifier("accountDetails.signOut")
            } footer: {
                Text("Signing out disconnects this device and removes saved credentials from Keychain.")
            }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            displayName = account?.displayName ?? ""
        }
        .confirmationDialog("Sign out of \(jid)?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                store.signOut(account: jid)
                dismiss()
            }
        } message: {
            Text("You can sign back in anytime with your address and password.")
        }
    }
}

// MARK: - Appearance Settings

struct AppearanceSettingsView: View {
    @Environment(SnikketStore.self) private var store

    var body: some View {
        Form {
            Section("Theme") {
                Picker("Appearance", selection: Binding(
                    get: { store.appearance },
                    set: { store.setAppearance($0) }
                )) {
                    ForEach(AppearancePreference.allCases) { pref in
                        Text(pref.label).tag(pref)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Notifications Settings

struct NotificationsSettingsView: View {
    @Environment(SnikketStore.self) private var store

    @State private var notifyFromUnknown = Settings.NotificationsFromUnknown.getBool()

    var body: some View {
        Form {
            Section("System Permission") {
                LabeledContent("Push Notifications") {
                    Text(store.permissions.notifications.rawValue)
                        .foregroundStyle(store.permissions.notifications.color)
                }

                if store.permissions.notifications == .notDetermined {
                    Button("Enable Notifications") {
                        Task { _ = await store.requestNotificationPermission() }
                    }
                } else {
                    Button("Open iOS Notification Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            }

            Section("Behavior") {
                Toggle("Notifications from Unknown Contacts", isOn: $notifyFromUnknown)
                    .onChange(of: notifyFromUnknown) { _, val in
                        Settings.NotificationsFromUnknown.setValue(val)
                    }
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.refreshPermissions() }
    }
}

// MARK: - Media Settings

struct MediaSettingsView: View {
    @State private var imageQuality = Settings.imageQuality.getString() ?? ImageQuality.medium.rawValue
    @State private var videoQuality = Settings.videoQuality.getString() ?? VideoQuality.medium.rawValue
    @State private var autoDownloadMB = max(1, Settings.fileDownloadSizeLimit.getInt())
    @State private var linkPreviews = Settings.linkPreviews.getBool()

    var body: some View {
        Form {
            Section("Upload Quality") {
                Picker("Image Quality", selection: $imageQuality) {
                    Text("Original").tag(ImageQuality.original.rawValue)
                    Text("Highest").tag(ImageQuality.highest.rawValue)
                    Text("High").tag(ImageQuality.high.rawValue)
                    Text("Medium").tag(ImageQuality.medium.rawValue)
                    Text("Low").tag(ImageQuality.low.rawValue)
                }
                .onChange(of: imageQuality) { _, val in Settings.imageQuality.setValue(val) }

                Picker("Video Quality", selection: $videoQuality) {
                    Text("Original").tag(VideoQuality.original.rawValue)
                    Text("High").tag(VideoQuality.high.rawValue)
                    Text("Medium").tag(VideoQuality.medium.rawValue)
                    Text("Low").tag(VideoQuality.low.rawValue)
                }
                .onChange(of: videoQuality) { _, val in Settings.videoQuality.setValue(val) }
            }

            Section("Downloads & Previews") {
                Stepper("Auto-download up to \(autoDownloadMB) MB", value: $autoDownloadMB, in: 1...50)
                    .onChange(of: autoDownloadMB) { _, val in Settings.fileDownloadSizeLimit.setValue(val) }

                Toggle("Show Link Previews", isOn: $linkPreviews)
                    .onChange(of: linkPreviews) { _, val in Settings.linkPreviews.setValue(val) }
            }
        }
        .navigationTitle("Media & Downloads")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Live Permissions Dashboard

struct PermissionsSettingsView: View {
    @Environment(SnikketStore.self) private var store

    var body: some View {
        List {
            Section {
                permissionRow(
                    icon: "bell.badge.fill",
                    tint: SnikketTheme.accent,
                    title: "Notifications",
                    subtitle: "New messages and incoming calls",
                    state: store.permissions.notifications
                )
                permissionRow(
                    icon: "camera.fill",
                    tint: .indigo,
                    title: "Camera",
                    subtitle: "QR scanning, photos, and video calls",
                    state: store.permissions.camera
                )
                permissionRow(
                    icon: "mic.fill",
                    tint: SnikketTheme.onlineGreen,
                    title: "Microphone",
                    subtitle: "Voice notes and voice or video calls",
                    state: store.permissions.microphone
                )
                permissionRow(
                    icon: "photo.fill",
                    tint: .pink,
                    title: "Photos",
                    subtitle: "Sending and saving chat media",
                    state: store.permissions.photos
                )
                permissionRow(
                    icon: "location.fill",
                    tint: .orange,
                    title: "Location",
                    subtitle: "Optional location pins in chats",
                    state: store.permissions.location
                )
            } header: {
                Text("Permission Status")
            } footer: {
                Text("Snikket only requests Camera, Microphone, Photos, and Location when you use those features.")
            }

            Section {
                if store.permissions.notifications == .notDetermined {
                    Button("Enable Notifications") {
                        Task { _ = await store.requestNotificationPermission() }
                    }
                }
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Permissions")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.refreshPermissions()
        }
    }

    private func permissionRow(icon: String, tint: Color, title: String, subtitle: String, state: PermissionState) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(state.rawValue)
                .font(.caption.weight(.semibold))
                .foregroundStyle(state.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(state.color.opacity(0.14), in: Capsule())
        }
    }
}

// MARK: - Advanced Settings (Hidden behind collapsed DisclosureGroup)

struct AdvancedSettingsView: View {
    @State private var omemoDefault = (Settings.messageEncryption.getString() ?? "omemo") == "omemo"
    @State private var deliveryReceipts = Settings.MessageDeliveryReceiptsEnabled.getBool()
    @State private var sendOnReturn = Settings.SendMessageOnReturn.getBool()
    @State private var messageCarbons = Settings.enableMessageCarbons.getBool()

    var body: some View {
        Form {
            Section {
                Toggle("Automatic OMEMO Encryption", isOn: $omemoDefault)
                    .onChange(of: omemoDefault) { _, enabled in
                        Settings.messageEncryption.setValue(enabled ? ChatEncryption.omemo.rawValue : ChatEncryption.none.rawValue)
                    }
            } header: {
                Text("Encryption")
            } footer: {
                Text("When enabled, Snikket automatically encrypts chats using OMEMO and falls back cleanly only if the other person's app does not publish any OMEMO devices.")
            }

            Section("Messaging") {
                Toggle("Message Carbons (Multi-Device Sync)", isOn: $messageCarbons)
                    .onChange(of: messageCarbons) { _, val in Settings.enableMessageCarbons.setValue(val) }
                Toggle("Delivery Receipts", isOn: $deliveryReceipts)
                    .onChange(of: deliveryReceipts) { _, val in Settings.MessageDeliveryReceiptsEnabled.setValue(val) }
                Toggle("Send on Return Key", isOn: $sendOnReturn)
                    .onChange(of: sendOnReturn) { _, val in Settings.SendMessageOnReturn.setValue(val) }
            }
        }
        .navigationTitle("Advanced Options")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct OMEMOFingerprintsView: View {
    let accountJid: String

    private var ownIdentities: [Identity] {
        DBOMEMOStore.instance.identities(forAccount: BareJID(accountJid), andName: accountJid)
    }

    var body: some View {
        List {
            Section("This Device & Your Account") {
                if ownIdentities.isEmpty {
                    Text("OMEMO identity keys are created automatically once connected.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(ownIdentities.indices, id: \.self) { idx in
                        let item = ownIdentities[idx]
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.own ? "This Device (ID \(item.address.deviceId))" : "Device \(item.address.deviceId)")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(item.status.isActive ? "Active" : "Inactive")
                                    .font(.caption)
                                    .foregroundStyle(item.status.isActive ? SnikketTheme.onlineGreen : .secondary)
                            }
                            Text(formatFingerprint(item.fingerprint))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Encryption Keys")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func formatFingerprint(_ raw: String) -> String {
        stride(from: 0, to: raw.count, by: 8).map { i in
            let start = raw.index(raw.startIndex, offsetBy: i)
            let end = raw.index(start, offsetBy: min(8, raw.count - i))
            return String(raw[start..<end])
        }.joined(separator: " ")
    }
}

struct BlockedContactsView: View {
    let accountJid: String
    @State private var blockedJids: [String] = []

    var body: some View {
        List {
            if blockedJids.isEmpty {
                ContentUnavailableView(
                    "No Blocked Contacts",
                    systemImage: "hand.thumbsup",
                    description: Text("People you block will appear here.")
                )
            } else {
                ForEach(blockedJids, id: \.self) { jid in
                    Text(jid)
                }
                .onDelete(perform: unblock)
            }
        }
        .navigationTitle("Blocked Contacts")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadBlocked() }
    }

    private func loadBlocked() {
        let bare = BareJID(accountJid)
        if let client = XmppService.instance.getClient(for: bare),
           let mod: BlockingCommandModule = client.modulesManager.getModule(BlockingCommandModule.ID) {
            blockedJids = mod.blockedJids?.map(\.stringValue).sorted() ?? []
        }
    }

    private func unblock(at offsets: IndexSet) {
        let bare = BareJID(accountJid)
        let toUnblock = offsets.map { JID(BareJID(blockedJids[$0])) }
        if let client = XmppService.instance.getClient(for: bare),
           let mod: BlockingCommandModule = client.modulesManager.getModule(BlockingCommandModule.ID) {
            mod.unblock(jids: toUnblock, completionHandler: { _ in
                Task { @MainActor in loadBlocked() }
            })
        }
        blockedJids.remove(atOffsets: offsets)
    }
}

struct ServerFeaturesView: View {
    let accountJid: String

    private var features: [String] {
        let bare = BareJID(accountJid)
        return (AccountSettings.KnownServerFeatures(bare).getStrings() ?? []).sorted()
    }

    var body: some View {
        List {
            if features.isEmpty {
                Text("Connect to \(BareJID(accountJid).domain) to inspect advertised XMPP features.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(features, id: \.self) { feature in
                    Text(feature)
                        .font(.caption.monospaced())
                }
            }
        }
        .navigationTitle("Server Capabilities")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - About Screen (App-Store-Compliant)

struct AboutSnikketView: View {
    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image("appLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    Text("Snikket")
                        .font(.title2.bold())
                    Text("Version \(AppVersionInfo.shortVersion) (\(AppVersionInfo.buildNumber))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }

            Section("Resources") {
                if let site = URL(string: "https://snikket.org") {
                    Link(destination: site) {
                        Label("Snikket Website", systemImage: "globe")
                    }
                }
                if let privacy = URL(string: "https://snikket.org/app/privacy/") {
                    Link(destination: privacy) {
                        Label("Privacy Policy", systemImage: "hand.raised")
                    }
                }
                if let source = URL(string: "https://github.com/iyaso/snikket-ios") {
                    Link(destination: source) {
                        Label("Source Code (GPLv3)", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum AppVersionInfo {
    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    static var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }
}
