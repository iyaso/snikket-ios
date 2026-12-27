//
// StartChatAndContactsViews.swift
//
// Modern Contacts list, Start Chat sheet, Add Contact sheet, Join Group sheet,
// Chat Details screen (with collapsed Advanced encryption details), and Global Search.
//

import Shared
import SwiftUI
import TigaseSwift
import TigaseSwiftOMEMO

// MARK: - Contacts Tab

struct ContactsListView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var searchText = ""

    private var filteredContacts: [ContactSummary] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.contacts }
        return store.contacts.filter {
            $0.displayName.lowercased().contains(q) || $0.jid.lowercased().contains(q)
        }
    }

    private var onlineContacts: [ContactSummary] {
        filteredContacts.filter { $0.presence.showsDot }
    }

    var body: some View {
        List {
            Section {
                Button {
                    router.presentSheet(.inviteFriend)
                } label: {
                    Label("Invite a Friend", systemImage: "qrcode")
                        .font(.body.weight(.medium))
                }
                Button {
                    router.presentSheet(.addContact(jid: nil, name: nil, preauth: nil))
                } label: {
                    Label("Add Contact by Address", systemImage: "person.badge.plus")
                }
                Button {
                    router.presentSheet(.joinGroup(jid: nil, password: nil))
                } label: {
                    Label("Join Group Chat", systemImage: "person.3.fill")
                }
            }

            if !onlineContacts.isEmpty {
                Section("Online") {
                    ForEach(onlineContacts) { contact in
                        contactRow(contact)
                    }
                }
            }

            Section("All Contacts") {
                if filteredContacts.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? "No Contacts Yet" : "No Matches",
                        systemImage: "person.2",
                        description: Text(searchText.isEmpty ? "Invite a friend or add someone by their address." : "Try a different name or address.")
                    )
                } else {
                    ForEach(filteredContacts) { contact in
                        contactRow(contact)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, prompt: "Search contacts")
        .navigationTitle("Contacts")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    router.presentSheet(.qrScanner(.addContactOrJoin))
                } label: {
                    Image(systemName: "qrcode.viewfinder")
                }
                .accessibilityLabel("Scan QR Code")
            }
        }
    }

    private func contactRow(_ contact: ContactSummary) -> some View {
        Button {
            let key = store.openOrCreateDirectChat(account: contact.account, jid: contact.jid)
            router.openChat(key, isRegularWidth: sizeClass == .regular)
        } label: {
            HStack(spacing: 12) {
                AvatarBadgeView(
                    displayName: contact.displayName,
                    seed: contact.jid,
                    image: store.avatarImage(account: contact.account, jid: contact.jid),
                    presence: contact.presence,
                    size: 42
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(contact.displayName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(contact.statusMessage ?? contact.jid)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Start Chat Sheet

struct StartChatSheetView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""

    private var matchingContacts: [ContactSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.contacts }
        return store.contacts.filter {
            $0.displayName.lowercased().contains(q) || $0.jid.lowercased().contains(q)
        }
    }

    private var directHandleCandidate: String? {
        if case .accountHandle(let local, let domain) = InviteParser.parse(query) {
            return "\(local)@\(domain)"
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            List {
                if let candidate = directHandleCandidate, let account = store.primaryAccountJid {
                    Section("Direct Message") {
                        Button {
                            let key = store.openOrCreateDirectChat(account: account, jid: candidate)
                            dismiss()
                            router.openChat(key, isRegularWidth: sizeClass == .regular)
                        } label: {
                            Label("Message \(candidate)", systemImage: "paperplane.circle.fill")
                                .font(.headline)
                        }
                    }
                }

                Section {
                    Button {
                        dismiss()
                        Task { @MainActor in
                            router.presentSheet(.inviteFriend)
                        }
                    } label: {
                        Label("Invite a Friend", systemImage: "qrcode")
                    }
                    Button {
                        dismiss()
                        Task { @MainActor in
                            router.presentSheet(.joinGroup(jid: nil, password: nil))
                        }
                    } label: {
                        Label("Join Group Chat", systemImage: "person.3.fill")
                    }
                    Button {
                        dismiss()
                        Task { @MainActor in
                            router.presentSheet(.qrScanner(.addContactOrJoin))
                        }
                    } label: {
                        Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                    }
                }

                Section("Contacts") {
                    if matchingContacts.isEmpty {
                        Text("Enter a contact's address (name@server.tld) in the search bar above.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(matchingContacts) { contact in
                            Button {
                                let key = store.openOrCreateDirectChat(account: contact.account, jid: contact.jid)
                                dismiss()
                                router.openChat(key, isRegularWidth: sizeClass == .regular)
                            } label: {
                                HStack(spacing: 12) {
                                    AvatarBadgeView(
                                        displayName: contact.displayName,
                                        seed: contact.jid,
                                        image: store.avatarImage(account: contact.account, jid: contact.jid),
                                        presence: contact.presence,
                                        size: 38
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(contact.displayName)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text(contact.jid)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search contacts or enter address")
            .navigationTitle("New Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Add Contact Sheet

struct AddContactSheetView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss

    @State private var jidText: String
    @State private var displayName: String
    let preauth: String?

    init(jid: String?, name: String?, preauth: String?) {
        _jidText = State(initialValue: jid ?? "")
        _displayName = State(initialValue: name ?? "")
        self.preauth = preauth
    }

    private var isValidHandle: Bool {
        if case .accountHandle = InviteParser.parse(jidText) { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Contact") {
                    TextField("Address (name@server.tld)", text: $jidText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                    TextField("Display Name (optional)", text: $displayName)
                }

                Section {
                    Button("Add & Start Chat") {
                        guard let account = store.primaryAccountJid else { return }
                        let clean = jidText.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.addContact(account: account, jid: clean, name: displayName, preauth: preauth)
                        let key = store.openOrCreateDirectChat(account: account, jid: clean)
                        dismiss()
                        router.openChat(key, isRegularWidth: sizeClass == .regular)
                    }
                    .font(.headline)
                    .disabled(!isValidHandle || store.primaryAccountJid == nil)
                }
            }
            .navigationTitle("Add Contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Join Group Sheet

struct JoinGroupSheetView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var roomAddress: String
    @State private var nickname: String = ""
    @State private var password: String
    @State private var errorMessage: String?

    init(jid: String?, password: String?) {
        _roomAddress = State(initialValue: jid ?? "")
        _password = State(initialValue: password ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Group Details") {
                    TextField("Group address (group@groups.server.tld)", text: $roomAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                    TextField("Your Nickname", text: $nickname)
                    SecureField("Password (optional)", text: $password)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.footnote)
                    }
                }

                Section {
                    Button("Join Group") {
                        joinGroup()
                    }
                    .font(.headline)
                    .disabled(roomAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Join Group")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if nickname.isEmpty {
                    nickname = store.primaryAccount?.displayName ?? ""
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func joinGroup() {
        guard let accountStr = store.primaryAccountJid else {
            errorMessage = "No active account available."
            return
        }
        let accountJid = BareJID(accountStr)
        let roomJid = BareJID(roomAddress.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let local = roomJid.localPart, !local.isEmpty else {
            errorMessage = "Enter a valid group address like team@groups.example.org."
            return
        }
        let chosenNick = nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (accountJid.localPart ?? "Me")
            : nickname.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let client = XmppService.instance.getClient(for: accountJid),
              let mucModule: MucModule = client.modulesManager.getModule(MucModule.ID) else {
            errorMessage = "Account is currently offline. Connect first and try again."
            return
        }

        _ = mucModule.join(
            roomName: local,
            mucServer: roomJid.domain,
            nickname: chosenNick,
            password: password.isEmpty ? nil : password,
            onJoined: { room in
                room.registerForTigasePushNotification(true, completionHandler: { _ in })
            }
        )
        PEPBookmarksModule.updateOrAdd(
            for: accountJid,
            bookmark: Bookmarks.Conference(name: local, jid: JID(roomJid), autojoin: true, nick: chosenNick, password: password.isEmpty ? nil : password)
        )
        store.refreshChats()
        dismiss()
        router.openChat(ChatKey(account: accountStr, jid: roomJid.stringValue, kind: .room))
    }
}

// MARK: - Global Search View

struct GlobalSearchView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var query = ""
    @State private var messageResults: [SearchResultItem] = []

    private var matchingChats: [ChatSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return store.chats.filter {
            $0.title.lowercased().contains(q) || $0.key.jid.lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView(
                    "Search Messages & Chats",
                    systemImage: "magnifyingglass",
                    description: Text("Find conversations, contacts, or words from your chat history.")
                )
            } else if matchingChats.isEmpty && messageResults.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                if !matchingChats.isEmpty {
                    Section("Conversations") {
                        ForEach(matchingChats) { chat in
                            Button {
                                router.openChat(chat.key, isRegularWidth: sizeClass == .regular)
                            } label: {
                                HStack(spacing: 12) {
                                    AvatarBadgeView(
                                        displayName: chat.title,
                                        seed: chat.key.jid,
                                        image: store.avatarImage(account: chat.key.account, jid: chat.key.jid),
                                        isGroup: chat.isGroup,
                                        presence: chat.presence,
                                        size: 38
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(chat.title).font(.headline).foregroundStyle(.primary)
                                        Text(chat.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !messageResults.isEmpty {
                    Section("Messages") {
                        ForEach(messageResults) { result in
                            Button {
                                router.openChat(result.chatKey, isRegularWidth: sizeClass == .regular)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(result.chatTitle)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text(result.timestamp, format: .dateTime.month(.abbreviated).day().hour().minute())
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(result.snippet)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search messages or chats")
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            messageResults = store.searchMessages(query: query)
        }
    }
}

// MARK: - Chat Details View

struct ChatDetailsView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    let key: ChatKey

    @State private var showAdvancedEncryption = false
    @State private var confirmClearHistory = false
    @State private var confirmBlock = false

    private var summary: ChatSummary? {
        store.chats.first(where: { $0.key == key })
    }

    private var displayName: String {
        summary?.title ?? PEPDisplayNameModule.getDisplayName(account: BareJID(key.account), for: BareJID(key.jid))
    }

    private var mediaAttachments: [MessageItem] {
        (store.messagesByChat[key.id] ?? []).filter {
            if case .attachment = $0.content { return true }
            return false
        }
    }

    private var roomParticipants: [String] {
        guard let room = DBChatStore.instance.getChat(for: BareJID(key.account), with: BareJID(key.jid)) as? DBRoom else {
            return []
        }
        return room.presences.keys.sorted()
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    AvatarBadgeView(
                        displayName: displayName,
                        seed: key.jid,
                        image: store.avatarImage(account: key.account, jid: key.jid),
                        isGroup: key.kind != .direct,
                        presence: summary?.presence ?? .offline,
                        size: 84
                    )
                    VStack(spacing: 3) {
                        Text(displayName)
                            .font(.title2.bold())
                        Text(key.jid)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 12) {
                        if key.kind == .direct {
                            quickActionButton(icon: "phone.fill", label: "Audio") {
                                startCall(video: false)
                            }
                            quickActionButton(icon: "video.fill", label: "Video") {
                                startCall(video: true)
                            }
                        }
                        quickActionButton(
                            icon: (summary?.isMuted ?? false) ? "bell.slash.fill" : "bell.fill",
                            label: (summary?.isMuted ?? false) ? "Unmute" : "Mute"
                        ) {
                            store.toggleMute(key)
                        }
                        quickActionButton(
                            icon: (summary?.isPinned ?? false) ? "pin.slash.fill" : "pin.fill",
                            label: (summary?.isPinned ?? false) ? "Unpin" : "Pin"
                        ) {
                            store.togglePin(key)
                        }
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if !mediaAttachments.isEmpty {
                Section("Shared Media") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(mediaAttachments.prefix(12)) { item in
                                if case .attachment(let url, let filename, let mime, _, let localURL, _) = item.content {
                                    Button {
                                        router.presentSheet(.mediaViewer(MediaViewerPayload(
                                            id: item.id,
                                            title: filename ?? "Media",
                                            subtitle: nil,
                                            localURL: localURL,
                                            remoteURL: URL(string: url),
                                            mimeType: mime
                                        )))
                                    } label: {
                                        ZStack {
                                            if let localURL, let uiImage = UIImage(contentsOfFile: localURL.path) {
                                                Image(uiImage: uiImage)
                                                    .resizable()
                                                    .scaledToFill()
                                            } else {
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .fill(SnikketTheme.surfaceTertiary)
                                                Image(systemName: "doc.fill")
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .frame(width: 76, height: 76)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            if !roomParticipants.isEmpty {
                Section("Participants (\(roomParticipants.count))") {
                    ForEach(roomParticipants, id: \.self) { nick in
                        HStack(spacing: 10) {
                            AvatarBadgeView(displayName: nick, seed: nick, size: 32)
                            Text(nick)
                        }
                    }
                }
            }

            Section {
                DisclosureGroup("Advanced & Encryption", isExpanded: $showAdvancedEncryption) {
                    let identities = DBOMEMOStore.instance.identities(forAccount: BareJID(key.account), andName: key.jid)
                    LabeledContent("End-to-End Encryption") {
                        Text(identities.isEmpty ? "Automatic" : "OMEMO Active (\(identities.count) device\(identities.count == 1 ? "" : "s"))")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(identities.indices, id: \.self) { idx in
                        let identity = identities[idx]
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Device \(identity.address.deviceId)")
                                .font(.caption.weight(.semibold))
                            Text(identity.fingerprint)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            Section {
                Button("Clear Chat History", role: .destructive) {
                    confirmClearHistory = true
                }
                if key.kind == .direct {
                    Button("Block Contact", role: .destructive) {
                        confirmBlock = true
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear chat history on this device?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) {
                DBChatHistoryStore.instance.removeHistory(for: BareJID(key.account), with: BareJID(key.jid))
                store.loadMessages(for: key)
            }
        }
        .confirmationDialog("Block \(displayName)?", isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("Block Contact", role: .destructive) {
                let accountJid = BareJID(key.account)
                if let client = XmppService.instance.getClient(for: accountJid),
                   let blocking: BlockingCommandModule = client.modulesManager.getModule(BlockingCommandModule.ID) {
                    blocking.block(jids: [JID(BareJID(key.jid))], completionHandler: { _ in })
                }
                dismiss()
            }
        }
    }

    private func quickActionButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.headline)
                Text(label)
                    .font(.caption2.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .snikketGlassSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true)
        .buttonStyle(.plain)
    }

    private func startCall(video: Bool) {
        let accountJid = BareJID(key.account)
        let peerJid = BareJID(key.jid)
        let media: [Call.Media] = video ? [.audio, .video] : [.audio]
        let call = Call(account: accountJid, with: peerJid, sid: UUID().uuidString, direction: .outgoing, media: media, sessionId: nil)
        CallManager.instance?.reportOutgoingCall(call, completionHandler: { result in
            Task { @MainActor in
                if case .success = result {
                    router.activeCallPresented = true
                }
            }
        })
    }
}
