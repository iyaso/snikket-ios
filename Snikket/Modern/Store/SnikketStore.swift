//
// SnikketStore.swift
//
// Centralized @MainActor @Observable reactive store bridging the existing
// TigaseSwift / SQLite / OMEMO / WebRTC / CallKit backend to SwiftUI views.
//

import AVFoundation
import CoreLocation
import Foundation
import Observation
import Photos
import Shared
import SwiftUI
import TigaseSwift
import TigaseSwiftOMEMO
import UIKit
import UserNotifications

// MARK: - Reactive Value Snapshots

enum ConnectionPhase: String, Hashable, Sendable {
    case connected
    case connecting
    case disconnected
    case error

    var label: String {
        switch self {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .disconnected: return "Offline"
        case .error: return "Needs Attention"
        }
    }

    var color: Color {
        switch self {
        case .connected: return SnikketTheme.onlineGreen
        case .connecting: return SnikketTheme.awayAmber
        case .disconnected: return SnikketTheme.offlineGray
        case .error: return SnikketTheme.busyRed
        }
    }
}

struct AccountSnapshot: Identifiable, Hashable, Sendable {
    let jid: String
    let displayName: String
    let domain: String
    let isActive: Bool
    let connection: ConnectionPhase
    let lastError: String?

    var id: String { jid }
}

struct ChatSummary: Identifiable, Hashable, Sendable {
    let key: ChatKey
    let title: String
    let subtitle: String
    let timestamp: Date
    let unreadCount: Int
    let presence: PresenceStatus
    let isMuted: Bool
    let isPinned: Bool
    let isArchived: Bool
    let isTyping: Bool
    let lastOutgoing: Bool
    let lastDeliveryFailed: Bool

    var id: String { key.id }
    var isGroup: Bool { key.kind != .direct }
}

enum ChatFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case unread = "Unread"
    case groups = "Groups"
    case archived = "Archived"

    var id: String { rawValue }
}

enum MessageContentKind: Hashable, Sendable {
    case text(String)
    case attachment(url: String, filename: String?, mimeType: String?, fileSize: Int?, localURL: URL?, state: Int)
    case linkPreview(url: String)
    case invitation(channelJid: String, inviter: String)
    case location(latitude: Double, longitude: Double, label: String?)
    case voiceNote(url: String, localURL: URL?, durationSeconds: Double?)
    case call(summary: String, isVideo: Bool, successful: Bool, durationSeconds: Int, outcome: ChatCallAppendix.Outcome)
}

struct MessageItem: Identifiable, Hashable, Sendable {
    let id: Int
    let account: String
    let jid: String
    let timestamp: Date
    let isOutgoing: Bool
    let isError: Bool
    let isUnread: Bool
    let isUnsent: Bool
    let isDelivered: Bool
    let isRead: Bool
    let isEncrypted: Bool
    let senderName: String?
    let errorDescription: String?
    let content: MessageContentKind
    let replyPreview: String?
    let reactions: [String: Int]
}

struct ContactSummary: Identifiable, Hashable, Sendable {
    let account: String
    let jid: String
    let displayName: String
    let presence: PresenceStatus
    let statusMessage: String?

    var id: String { "\(account)|\(jid)" }
}

enum PermissionState: String, Hashable, Sendable {
    case granted = "Allowed"
    case limited = "Limited"
    case denied = "Off"
    case notDetermined = "Not Asked"

    var isUsable: Bool {
        self == .granted || self == .limited
    }

    var color: Color {
        switch self {
        case .granted: return SnikketTheme.onlineGreen
        case .limited: return SnikketTheme.awayAmber
        case .denied: return SnikketTheme.busyRed
        case .notDetermined: return .secondary
        }
    }
}

struct PermissionSnapshot: Hashable, Sendable {
    var notifications: PermissionState = .notDetermined
    var camera: PermissionState = .notDetermined
    var microphone: PermissionState = .notDetermined
    var photos: PermissionState = .notDetermined
    var location: PermissionState = .notDetermined
}

enum AppearancePreference: String, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case light = "light"
    case dark = "dark"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct SearchResultItem: Identifiable, Hashable, Sendable {
    let id: Int
    let chatKey: ChatKey
    let chatTitle: String
    let snippet: String
    let timestamp: Date
}

// MARK: - SnikketStore

@MainActor
@Observable
final class SnikketStore {
    static let shared = SnikketStore()

    // MARK: - Published Reactive State
    var accounts: [AccountSnapshot] = []
    var chats: [ChatSummary] = []
    var contacts: [ContactSummary] = []
    var messagesByChat: [String: [MessageItem]] = [:]
    var permissions: PermissionSnapshot = PermissionSnapshot()
    var appearance: AppearancePreference = .auto
    var totalUnreadCount: Int = 0
    var activeFilter: ChatFilter = .all
    var searchQuery: String = ""

    /// Local reactions keyed by message ID (augmented alongside XMPP reactions)
    var localReactions: [Int: [String: Int]] = [:]

    /// Attachment message IDs currently being downloaded / decrypted by DownloadManager
    var downloadingAttachmentIds: Set<Int> = []

    /// Local pinned & archived chat IDs persisted in UserDefaults
    private var pinnedChatIds: Set<String> {
        didSet { UserDefaults.standard.set(Array(pinnedChatIds), forKey: Self.pinnedKey) }
    }
    private var archivedChatIds: Set<String> {
        didSet { UserDefaults.standard.set(Array(archivedChatIds), forKey: Self.archivedKey) }
    }

    /// Tracks whether the dismissible first-open notifications sheet has been shown
    var hasSeenPermissionsSheet: Bool {
        didSet { UserDefaults.standard.set(hasSeenPermissionsSheet, forKey: Self.permissionsPromptedKey) }
    }

    private static let pinnedKey = "modern.pinnedChats"
    private static let archivedKey = "modern.archivedChats"
    private static let permissionsPromptedKey = "modern.hasSeenPermissionsSheet"

    private var observers: [NSObjectProtocol] = []
    private var isStarted = false
    private var pendingRefreshAllTask: Task<Void, Never>?
    private var pendingMessageRefreshTask: Task<Void, Never>?
    private var pendingMessageTargets: Set<String> = []
    #if DEBUG && targetEnvironment(simulator)
    var isPreviewDataActive = false
    #endif

    // MARK: - Computed Helpers

    var hasAccounts: Bool { !accounts.isEmpty }
    var primaryAccount: AccountSnapshot? { accounts.first(where: { $0.isActive }) ?? accounts.first }
    var primaryAccountJid: String? { primaryAccount?.jid }

    var filteredChats: [ChatSummary] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return chats.filter { chat in
            switch activeFilter {
            case .all:
                if chat.isArchived { return false }
            case .unread:
                if chat.isArchived || chat.unreadCount == 0 { return false }
            case .groups:
                if chat.isArchived || !chat.isGroup { return false }
            case .archived:
                if !chat.isArchived { return false }
            }
            if query.isEmpty { return true }
            return chat.title.lowercased().contains(query)
                || chat.subtitle.lowercased().contains(query)
                || chat.key.jid.lowercased().contains(query)
        }
        .sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.timestamp > rhs.timestamp
        }
    }

    var overallConnectionPhase: ConnectionPhase {
        if accounts.isEmpty { return .disconnected }
        if accounts.contains(where: { $0.connection == .connected }) { return .connected }
        if accounts.contains(where: { $0.connection == .connecting }) { return .connecting }
        if accounts.contains(where: { $0.connection == .error }) { return .error }
        return .disconnected
    }

    // MARK: - Lifecycle

    init() {
        self.pinnedChatIds = Set(UserDefaults.standard.stringArray(forKey: Self.pinnedKey) ?? [])
        self.archivedChatIds = Set(UserDefaults.standard.stringArray(forKey: Self.archivedKey) ?? [])
        self.hasSeenPermissionsSheet = UserDefaults.standard.bool(forKey: Self.permissionsPromptedKey)
        if let rawAppearance = Settings.appearance.getString(),
           let pref = AppearancePreference(rawValue: rawAppearance) {
            self.appearance = pref
        }
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        installObservers()
        refreshAll()
        Task {
            await refreshPermissions()
        }
    }

    private func installObservers() {
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            AccountManager.ACCOUNT_CHANGED,
            XmppService.ACCOUNT_STATE_CHANGED,
            XmppService.CONTACT_PRESENCE_CHANGED,
            DBChatStore.CHAT_OPENED,
            DBChatStore.CHAT_CLOSED,
            DBChatStore.CHAT_UPDATED,
            DBChatStore.MUC_UPDATED,
            DBChatStore.UNREAD_MESSAGES_COUNT_CHANGED,
            DBRosterStore.ITEM_UPDATED,
            AvatarManager.AVATAR_CHANGED,
            Settings.SETTINGS_CHANGED,
        ]
        // IMPORTANT: Use `queue: nil` so NotificationCenter never blocks background
        // serial queues (such as `db_chat_store`) with `-[NSOperation waitUntilFinished]`
        // waiting on the main thread, which would AB-BA deadlock with `DBChatStore.sync`.
        for name in names {
            let token = nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.scheduleRefreshAll()
                }
            }
            observers.append(token)
        }

        let messageNames: [Notification.Name] = [
            DBChatHistoryStore.MESSAGE_NEW,
            DBChatHistoryStore.MESSAGE_UPDATED,
            DBChatHistoryStore.MESSAGE_REMOVED,
            DBChatHistoryStore.MESSAGES_MARKED_AS_READ,
        ]
        for name in messageNames {
            let token = nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                let target: (account: String, jid: String)?
                if let item = note.object as? ChatViewItemProtocol {
                    target = (item.account.stringValue, item.jid.stringValue)
                } else {
                    target = nil
                }
                let newAttachment = (name == DBChatHistoryStore.MESSAGE_NEW) ? (note.object as? ChatAttachment) : nil
                DispatchQueue.main.async {
                    if let newAttachment {
                        self?.maybeAutoDownload(attachment: newAttachment)
                    }
                    self?.scheduleMessageRefresh(target: target)
                }
            }
            observers.append(token)
        }

        let downloadToken = nc.addObserver(forName: DownloadManager.DOWNLOAD_STATE_CHANGED, object: nil, queue: nil) { [weak self] note in
            guard let id = note.userInfo?["id"] as? Int,
                  let inProgress = note.userInfo?["inProgress"] as? Bool else {
                return
            }
            DispatchQueue.main.async {
                if inProgress {
                    self?.downloadingAttachmentIds.insert(id)
                } else {
                    self?.downloadingAttachmentIds.remove(id)
                }
            }
        }
        observers.append(downloadToken)
    }

    private func scheduleRefreshAll() {
        pendingRefreshAllTask?.cancel()
        pendingRefreshAllTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            self?.refreshAll()
        }
    }

    private func scheduleMessageRefresh(target: (account: String, jid: String)?) {
        if let target {
            pendingMessageTargets.insert("\(target.account)|\(target.jid)")
        }
        pendingMessageRefreshTask?.cancel()
        pendingMessageRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self else { return }
            let targets = self.pendingMessageTargets
            self.pendingMessageTargets.removeAll()
            self.refreshChats()
            if targets.isEmpty {
                if let visible = AppRouter.shared.visibleChat {
                    self.loadMessages(for: visible)
                }
                return
            }
            for raw in targets {
                let parts = raw.split(separator: "|", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let key = self.resolveChatKey(account: parts[0], jid: parts[1])
                if self.messagesByChat[key.id] != nil || AppRouter.shared.visibleChat == key {
                    self.loadMessages(for: key)
                }
            }
        }
    }

    // MARK: - Refresh Snapshots

    func refreshAll() {
        #if DEBUG && targetEnvironment(simulator)
        if isPreviewDataActive { return }
        #endif
        refreshAccounts()
        refreshChats()
        refreshContacts()
        if let rawAppearance = Settings.appearance.getString(),
           let pref = AppearancePreference(rawValue: rawAppearance) {
            appearance = pref
        }
    }

    func refreshAccounts() {
        let jids = AccountManager.getAccounts()
        accounts = jids.map { jid in
            let acc = AccountManager.getAccount(for: jid)
            let client = XmppService.instance.getClient(for: jid)
            let lastError = AccountSettings.LastError(jid).getString()
            let phase: ConnectionPhase
            if let client {
                switch client.state {
                case .connected: phase = .connected
                case .connecting: phase = .connecting
                default: phase = lastError != nil ? .error : .disconnected
                }
            } else {
                phase = lastError != nil ? .error : .disconnected
            }
            let display = AccountSettings.displayName(jid).getString()
                ?? acc?.nickname
                ?? jid.localPart
                ?? jid.stringValue
            return AccountSnapshot(
                jid: jid.stringValue,
                displayName: display,
                domain: jid.domain,
                isActive: acc?.active ?? true,
                connection: phase,
                lastError: lastError
            )
        }
    }

    func refreshChats() {
        #if DEBUG && targetEnvironment(simulator)
        if isPreviewDataActive { return }
        #endif
        let rawChats = DBChatStore.instance.getChats()
        var summaries: [ChatSummary] = []
        var unreadTotal = 0

        for item in rawChats {
            let accountStr = item.account.stringValue
            let jidStr = item.jid.bareJid.stringValue
            let kind: ChatKind
            let title: String
            let isMuted: Bool
            var isTyping = false

            if let room = item as? DBRoom {
                kind = .room
                title = room.name ?? room.roomJid.localPart ?? room.roomJid.stringValue
                isMuted = room.options.notifications == .none
            } else if let channel = item as? DBChannel {
                kind = .channel
                title = channel.name ?? channel.channelJid.localPart ?? channel.channelJid.stringValue
                isMuted = channel.options.notifications == .none
            } else if let dbChat = item as? DBChat {
                kind = .direct
                title = PEPDisplayNameModule.getDisplayName(account: item.account, for: item.jid.bareJid)
                isMuted = dbChat.options.notifications == .none
                isTyping = dbChat.remoteChatState == .composing
            } else {
                kind = .direct
                title = jidStr
                isMuted = false
            }

            let key = ChatKey(account: accountStr, jid: jidStr, kind: kind)
            let presence = presenceStatus(account: item.account, jid: item.jid.bareJid)
            let (subtitle, lastOutgoing) = formatLastActivity(item.lastActivity, isGroup: kind != .direct)
            unreadTotal += item.unread

            summaries.append(ChatSummary(
                key: key,
                title: title,
                subtitle: isTyping ? "typing…" : subtitle,
                timestamp: item.timestamp,
                unreadCount: item.unread,
                presence: presence,
                isMuted: isMuted,
                isPinned: pinnedChatIds.contains(key.id),
                isArchived: archivedChatIds.contains(key.id),
                isTyping: isTyping,
                lastOutgoing: lastOutgoing,
                lastDeliveryFailed: false
            ))
        }

        chats = summaries
        totalUnreadCount = unreadTotal
    }

    func refreshContacts() {
        var result: [ContactSummary] = []
        for account in accounts {
            let accountJid = BareJID(account.jid)
            let items = DBRosterStore.instance.getAll(for: accountJid)
            for item in items {
                let bare = item.jid.bareJid
                let presence = presenceStatus(account: accountJid, jid: bare)
                let statusMsg = bestPresence(account: accountJid, jid: bare)?.status
                let name = item.name?.isEmpty == false
                    ? item.name!
                    : PEPDisplayNameModule.getDisplayName(account: accountJid, for: bare)
                result.append(ContactSummary(
                    account: account.jid,
                    jid: bare.stringValue,
                    displayName: name,
                    presence: presence,
                    statusMessage: statusMsg
                ))
            }
        }
        contacts = result.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    // MARK: - Presence & Avatars

    private func bestPresence(account: BareJID, jid: BareJID) -> Presence? {
        guard let client = XmppService.instance.getClient(for: account),
              let presenceModule: PresenceModule = client.modulesManager.getModule(PresenceModule.ID) else {
            return nil
        }
        return presenceModule.presenceStore.getBestPresence(for: jid)
    }

    func presenceStatus(account: BareJID, jid: BareJID) -> PresenceStatus {
        guard let show = bestPresence(account: account, jid: jid)?.show else {
            return .offline
        }
        switch show {
        case .online: return .online
        case .chat: return .chat
        case .away: return .away
        case .xa: return .extendedAway
        case .dnd: return .busy
        }
    }

    func avatarImage(account: String, jid: String) -> UIImage? {
        AvatarManager.instance.avatar(for: BareJID(jid), on: BareJID(account))
    }

    // MARK: - Chat & Message Operations

    func resolveChatKey(account: String, jid: String) -> ChatKey {
        if let existing = DBChatStore.instance.getChat(for: BareJID(account), with: BareJID(jid)) {
            if existing is DBRoom { return ChatKey(account: account, jid: jid, kind: .room) }
            if existing is DBChannel { return ChatKey(account: account, jid: jid, kind: .channel) }
        }
        return ChatKey(account: account, jid: jid, kind: .direct)
    }

    @discardableResult
    func openOrCreateDirectChat(account: String, jid: String) -> ChatKey {
        #if DEBUG && targetEnvironment(simulator)
        if isPreviewDataActive {
            return chats.first(where: { $0.key.account == account && $0.key.jid == jid })?.key
                ?? ChatKey(account: account, jid: jid, kind: .direct)
        }
        #endif
        let accountJid = BareJID(account)
        let peerJid = BareJID(jid)
        if let existing = DBChatStore.instance.getChat(for: accountJid, with: peerJid) {
            let kind: ChatKind = existing is DBRoom ? .room : (existing is DBChannel ? .channel : .direct)
            return ChatKey(account: account, jid: jid, kind: kind)
        }
        if let client = XmppService.instance.getClient(for: accountJid),
           let messageModule: MessageModule = client.modulesManager.getModule(MessageModule.ID) {
            _ = messageModule.chatManager.getChatOrCreate(with: JID(peerJid), thread: nil)
        } else {
            _ = DBChatStore.instance.createChat(for: accountJid, jid: JID(peerJid), thread: nil)
        }
        refreshChats()
        return ChatKey(account: account, jid: jid, kind: .direct)
    }

    func loadMessages(for key: ChatKey, limit: Int = 120) {
        #if DEBUG && targetEnvironment(simulator)
        if isPreviewDataActive { return }
        #endif
        let accountJid = BareJID(key.account)
        let peerJid = BareJID(key.jid)
        DBChatHistoryStore.instance.history(for: accountJid, jid: peerJid, before: nil, limit: limit) { [weak self] rawItems in
            let attachmentsToCheck = rawItems.compactMap { $0 as? ChatAttachment }
            let mapped = rawItems.reversed().compactMap { item -> MessageItem? in
                self?.mapHistoryItem(item)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.messagesByChat[key.id] = mapped
                for attachment in attachmentsToCheck {
                    self.maybeAutoDownload(attachment: attachment)
                }
            }
        }
    }

    /// Automatically downloads incoming/synced `.new` attachments within the configured
    /// auto-download size limit when from a known contact, group, same server, or own device.
    func maybeAutoDownload(attachment: ChatAttachment) {
        guard DownloadStore.instance.url(for: "\(attachment.id)") == nil else {
            return
        }
        guard attachment.appendix.state == .new else {
            return
        }
        guard !DownloadManager.instance.downloadInProgress(for: attachment) else {
            downloadingAttachmentIds.insert(attachment.id)
            return
        }

        let sizeLimitMB = Settings.fileDownloadSizeLimit.integer()
        guard sizeLimitMB > 0 else { return }
        guard isEligibleForAutoDownload(attachment: attachment) else { return }

        let maxBytes: Int64 = sizeLimitMB >= (Int.max / (1024 * 1024))
            ? Int64.max
            : Int64(sizeLimitMB) * 1024 * 1024
        if DownloadManager.instance.download(item: attachment, maxSize: maxBytes) {
            downloadingAttachmentIds.insert(attachment.id)
        }
    }

    private func isEligibleForAutoDownload(attachment: ChatAttachment) -> Bool {
        if attachment.state.direction == .outgoing {
            return true
        }
        if attachment.jid.domain.caseInsensitiveCompare(attachment.account.domain) == .orderedSame {
            return true
        }
        if let chat = DBChatStore.instance.getChat(for: attachment.account, with: attachment.jid),
           (chat is DBRoom || chat is DBChannel) {
            return true
        }
        if let sessionObject = XmppService.instance.getClient(for: attachment.account)?.sessionObject,
           let rosterItem = RosterModule.getRosterStore(sessionObject).get(for: JID(attachment.jid)),
           rosterItem.subscription.isFrom || rosterItem.subscription.isTo {
            return true
        }
        let persistedRoster = DBRosterStore.instance.getAll(for: attachment.account)
        if persistedRoster.contains(where: { $0.jid.bareJid == attachment.jid && ($0.subscription.isFrom || $0.subscription.isTo) }) {
            return true
        }
        return false
    }

    /// Explicitly downloads (or retries) an attachment regardless of auto-download size limits.
    func downloadAttachment(messageId: Int, in key: ChatKey? = nil, force: Bool = true) {
        if DownloadStore.instance.url(for: "\(messageId)") != nil {
            if let key { loadMessages(for: key) }
            return
        }
        if DownloadManager.instance.downloadInProgress(for: messageId) {
            downloadingAttachmentIds.insert(messageId)
            return
        }
        downloadingAttachmentIds.insert(messageId)
        DBChatHistoryStore.instance.loadAttachment(id: messageId) { [weak self] attachment in
            guard let attachment else {
                Task { @MainActor [weak self] in
                    self?.downloadingAttachmentIds.remove(messageId)
                }
                return
            }
            let maxBytes: Int64
            if force {
                maxBytes = Int64.max
            } else {
                let mb = max(1, Settings.fileDownloadSizeLimit.integer())
                maxBytes = Int64(mb) * 1024 * 1024
            }
            let started = DownloadManager.instance.download(item: attachment, maxSize: maxBytes)
            if !started && !DownloadManager.instance.downloadInProgress(for: attachment) {
                Task { @MainActor [weak self] in
                    self?.downloadingAttachmentIds.remove(messageId)
                }
            }
        }
    }

    func message(withId id: Int, in key: ChatKey? = nil) -> MessageItem? {
        if let key, let match = messagesByChat[key.id]?.first(where: { $0.id == id }) {
            return match
        }
        for list in messagesByChat.values {
            if let match = list.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    private func mapHistoryItem(_ item: ChatViewItemProtocol) -> MessageItem? {
        guard let entry = item as? ChatEntry else { return nil }
        let state = entry.state
        let isOutgoing = state.direction == .outgoing
        let reactions = localReactions[entry.id] ?? [:]

        let content: MessageContentKind
        var replyPreview: String?

        if let msg = entry as? ChatMessage {
            if let loc = parseGeoURI(msg.message) {
                content = .location(latitude: loc.lat, longitude: loc.lon, label: nil)
            } else {
                let (parsedReply, cleanedBody) = extractReplyPrefix(from: msg.message)
                replyPreview = parsedReply
                content = .text(cleanedBody)
            }
        } else if let attachment = entry as? ChatAttachment {
            let localURL = DownloadStore.instance.url(for: "\(attachment.id)")
            let resolvedFilename = DownloadManager.inferFilename(
                filename: attachment.appendix.filename,
                urlString: attachment.url,
                localURL: localURL
            )
            let resolvedMime = DownloadManager.inferMimeType(
                mimeType: attachment.appendix.mimetype,
                filename: resolvedFilename,
                urlString: attachment.url,
                localURL: localURL
            )
            let lowerMime = resolvedMime?.lowercased() ?? ""
            let urlExt = URL(string: attachment.url)?.pathExtension.lowercased()
                ?? localURL?.pathExtension.lowercased()
                ?? ""
            let audioExtensions: Set<String> = ["m4a", "ogg", "opus", "aac", "mp3", "wav"]
            if lowerMime.hasPrefix("audio/") || audioExtensions.contains(urlExt) {
                content = .voiceNote(url: attachment.url, localURL: localURL, durationSeconds: nil)
            } else {
                content = .attachment(
                    url: attachment.url,
                    filename: resolvedFilename,
                    mimeType: resolvedMime,
                    fileSize: attachment.appendix.filesize,
                    localURL: localURL,
                    state: attachment.appendix.state.rawValue
                )
            }
        } else if let link = entry as? ChatLinkPreview {
            content = .linkPreview(url: link.url)
        } else if let invite = entry as? ChatInvitation {
            content = .invitation(
                channelJid: invite.appendix.channel.stringValue,
                inviter: invite.appendix.inviter.stringValue
            )
        } else if let callEntry = entry as? ChatCall {
            content = .call(
                summary: callEntry.summary,
                isVideo: callEntry.appendix.isVideo,
                successful: callEntry.appendix.successful,
                durationSeconds: callEntry.appendix.durationSeconds,
                outcome: callEntry.appendix.outcome
            )
        } else {
            return nil
        }

        return MessageItem(
            id: entry.id,
            account: entry.account.stringValue,
            jid: entry.jid.stringValue,
            timestamp: entry.timestamp,
            isOutgoing: isOutgoing,
            isError: state.isError,
            isUnread: state.isUnread,
            isUnsent: state == .outgoing_unsent,
            isDelivered: state == .outgoing_delivered || state == .outgoing_read,
            isRead: state == .outgoing_read,
            isEncrypted: entry.encryption == .decrypted,
            senderName: entry.authorNickname,
            errorDescription: entry.error,
            content: content,
            replyPreview: replyPreview,
            reactions: reactions
        )
    }

    func markChatAsRead(_ key: ChatKey) {
        let accountJid = BareJID(key.account)
        let peerJid = BareJID(key.jid)
        DBChatHistoryStore.instance.markAsRead(for: accountJid, with: peerJid)
        DBChatStore.instance.markAsRead(for: accountJid, with: peerJid)
        refreshChats()
    }

    func sendTextMessage(_ text: String, in key: ChatKey, replyingTo: MessageItem? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let body: String
        if let replyingTo {
            let quoted = snippet(for: replyingTo).replacingOccurrences(of: "\n", with: " ")
            body = "> \(quoted)\n\(trimmed)"
        } else {
            body = trimmed
        }

        let accountJid = BareJID(key.account)
        let peerJid = BareJID(key.jid)

        if let dbChat = DBChatStore.instance.getChat(for: accountJid, with: peerJid) as? DBChat {
            SilentOMEMOManager.sendMessage(chat: dbChat, body: body)
        } else if let room = DBChatStore.instance.getChat(for: accountJid, with: peerJid) as? DBRoom {
            room.sendMessage(body)
        } else if let channel = DBChatStore.instance.getChat(for: accountJid, with: peerJid) as? DBChannel {
            let msg = channel.createMessage(body)
            XmppService.instance.getClient(for: accountJid)?.context.writer?.write(msg)
        } else {
            _ = openOrCreateDirectChat(account: key.account, jid: key.jid)
            if let dbChat = DBChatStore.instance.getChat(for: accountJid, with: peerJid) as? DBChat {
                SilentOMEMOManager.sendMessage(chat: dbChat, body: body)
            }
        }
        loadMessages(for: key)
    }

    func sendLocation(latitude: Double, longitude: Double, in key: ChatKey) {
        let geo = String(format: "geo:%.6f,%.6f", latitude, longitude)
        sendTextMessage(geo, in: key)
    }

    func retryFailedMessage(_ message: MessageItem, in key: ChatKey) {
        let accountJid = BareJID(key.account)
        let peerJid = BareJID(key.jid)
        guard let dbChat = DBChatStore.instance.getChat(for: accountJid, with: peerJid) as? DBChat else { return }

        switch message.content {
        case .text(let body):
            SilentOMEMOManager.sendMessage(chat: dbChat, body: body)
        case .location(let lat, let lon, _):
            SilentOMEMOManager.sendMessage(chat: dbChat, body: String(format: "geo:%.6f,%.6f", lat, lon))
        case .attachment(let url, let filename, let mimeType, let size, let localURL, _):
            var appendix = ChatAttachmentAppendix()
            appendix.filename = filename
            appendix.mimetype = mimeType
            appendix.filesize = size
            MessageEventHandler.sendAttachment(chat: dbChat, originalUrl: localURL, uploadedUrl: url, appendix: appendix, completionHandler: nil)
        case .voiceNote(let url, let localURL, _):
            var appendix = ChatAttachmentAppendix()
            appendix.mimetype = "audio/mp4"
            appendix.filename = localURL?.lastPathComponent ?? "voice-note.m4a"
            MessageEventHandler.sendAttachment(chat: dbChat, originalUrl: localURL, uploadedUrl: url, appendix: appendix, completionHandler: nil)
        default:
            break
        }
        removeMessage(id: message.id, in: key)
    }

    func removeMessage(id: Int, in key: ChatKey) {
        let accountJid = BareJID(key.account)
        let peerJid = BareJID(key.jid)
        let items = DBChatHistoryStore.instance.history(for: accountJid, jid: peerJid, before: nil, limit: 200)
        if let target = items.first(where: { $0.id == id }) {
            DBChatHistoryStore.instance.remove(item: target)
        }
        loadMessages(for: key)
    }

    func toggleReaction(_ emoji: String, on messageId: Int, in key: ChatKey) {
        var bucket = localReactions[messageId] ?? [:]
        if let current = bucket[emoji], current > 0 {
            bucket.removeValue(forKey: emoji)
        } else {
            bucket[emoji] = 1
        }
        localReactions[messageId] = bucket
        if var list = messagesByChat[key.id], let idx = list.firstIndex(where: { $0.id == messageId }) {
            let old = list[idx]
            list[idx] = MessageItem(
                id: old.id,
                account: old.account,
                jid: old.jid,
                timestamp: old.timestamp,
                isOutgoing: old.isOutgoing,
                isError: old.isError,
                isUnread: old.isUnread,
                isUnsent: old.isUnsent,
                isDelivered: old.isDelivered,
                isRead: old.isRead,
                isEncrypted: old.isEncrypted,
                senderName: old.senderName,
                errorDescription: old.errorDescription,
                content: old.content,
                replyPreview: old.replyPreview,
                reactions: bucket
            )
            messagesByChat[key.id] = list
        }
    }

    func togglePin(_ key: ChatKey) {
        if pinnedChatIds.contains(key.id) {
            pinnedChatIds.remove(key.id)
        } else {
            pinnedChatIds.insert(key.id)
        }
        refreshChats()
    }

    func toggleArchive(_ key: ChatKey) {
        if archivedChatIds.contains(key.id) {
            archivedChatIds.remove(key.id)
        } else {
            archivedChatIds.insert(key.id)
        }
        refreshChats()
    }

    func toggleMute(_ key: ChatKey) {
        let accountJid = BareJID(key.account)
        let peerJid = BareJID(key.jid)
        guard let chat = DBChatStore.instance.getChat(for: accountJid, with: peerJid) else { return }
        if let dbChat = chat as? DBChat {
            var opts = dbChat.options
            opts.notifications = opts.notifications == .none ? .always : .none
            DBChatStore.instance.updateOptions(for: accountJid, jid: peerJid, options: opts, completionHandler: { [weak self] in
                Task { @MainActor in self?.refreshChats() }
            })
        } else if let room = chat as? DBRoom {
            var opts = room.options
            opts.notifications = opts.notifications == .none ? .always : .none
            DBChatStore.instance.updateOptions(for: accountJid, jid: peerJid, options: opts, completionHandler: { [weak self] in
                Task { @MainActor in self?.refreshChats() }
            })
        }
    }

    func closeChat(_ key: ChatKey) {
        let accountJid = BareJID(key.account)
        let peerJid = BareJID(key.jid)
        if let chat = DBChatStore.instance.getChat(for: accountJid, with: peerJid) {
            _ = DBChatStore.instance.close(for: accountJid, chat: chat)
        }
        pinnedChatIds.remove(key.id)
        archivedChatIds.remove(key.id)
        if AppRouter.shared.splitSelectedChat == key {
            AppRouter.shared.splitSelectedChat = nil
        }
        refreshChats()
    }

    // MARK: - Contacts & Inviter Auto-Add

    func addContact(account: String, jid: String, name: String?, preauth: String?) {
        let accountJid = BareJID(account)
        let contactJid = JID(BareJID(jid))
        if let client = XmppService.instance.getClient(for: accountJid) {
            if let rosterModule: RosterModule = client.modulesManager.getModule(RosterModule.ID) {
                rosterModule.rosterStore.add(jid: contactJid, name: name?.isEmpty == false ? name : nil, onSuccess: { _ in
                    if let presenceModule: PresenceModule = client.modulesManager.getModule(PresenceModule.ID) {
                        presenceModule.subscribe(to: contactJid, preauth: preauth)
                    }
                }, onError: nil)
            }
        }
        _ = openOrCreateDirectChat(account: account, jid: jid)
        refreshContacts()
    }

    /// Automatically adds the inviter contact and opens a chat after invite-based sign-up.
    func handlePostSignUpInviter(account: String, inviterJid: String?, preauth: String?) {
        guard let inviterJid, !inviterJid.isEmpty else { return }
        let key = openOrCreateDirectChat(account: account, jid: inviterJid)
        // Schedule roster add once XMPP session establishes (and attempt immediately if already connected)
        addContact(account: account, jid: inviterJid, name: nil, preauth: preauth)
        Task {
            try? await Task.sleep(for: .seconds(2))
            self.addContact(account: account, jid: inviterJid, name: nil, preauth: preauth)
        }
        AppRouter.shared.openChat(key)
    }

    // MARK: - Global Search

    func searchMessages(query: String) -> [SearchResultItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        let pattern = "%\(trimmed)%"
        let sql = """
        SELECT id, account, jid, timestamp, data
        FROM chat_history
        WHERE item_type = 0 AND data LIKE :q
        ORDER BY timestamp DESC
        LIMIT 80
        """
        guard let stmt = try? DBConnection.main.prepareStatement(sql) else { return [] }
        let rows: [SearchResultItem] = (try? stmt.query(["q": pattern] as [String: Any?], map: { cursor -> SearchResultItem? in
            guard let id: Int = cursor["id"],
                  let account: BareJID = cursor["account"],
                  let jid: BareJID = cursor["jid"],
                  let timestamp: Date = cursor["timestamp"],
                  let data: String = cursor["data"] else {
                return nil
            }
            let key = self.resolveChatKey(account: account.stringValue, jid: jid.stringValue)
            let title = self.chats.first(where: { $0.key == key })?.title
                ?? PEPDisplayNameModule.getDisplayName(account: account, for: jid)
            return SearchResultItem(id: id, chatKey: key, chatTitle: title, snippet: data, timestamp: timestamp)
        })) ?? []
        return rows
    }

    // MARK: - Sign Out

    func signOut(account jidString: String) {
        let jid = BareJID(jidString)
        if let client = XmppService.instance.getClient(for: jid) {
            client.disconnect(true)
        }
        _ = AccountManager.deleteAccount(for: jid)
        refreshAll()
        if !hasAccounts {
            hasSeenPermissionsSheet = false
            AppRouter.shared.resetForSignOut()
        }
    }

    func setAppearance(_ pref: AppearancePreference) {
        appearance = pref
        Settings.appearance.setValue(pref.rawValue)
    }

    // MARK: - Permissions (App-Store-Safe)

    func refreshPermissions() async {
        let notifSettings = await UNUserNotificationCenter.current().notificationSettings()
        let notifState: PermissionState
        switch notifSettings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: notifState = .granted
        case .denied: notifState = .denied
        case .notDetermined: notifState = .notDetermined
        @unknown default: notifState = .notDetermined
        }

        let cameraState: PermissionState = {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: return .granted
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        }()

        let micState: PermissionState = {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        }()

        let photosState: PermissionState = {
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .authorized: return .granted
            case .limited: return .limited
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        }()

        let locManager = CLLocationManager()
        let locationState: PermissionState = {
            switch locManager.authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse: return .granted
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        }()

        permissions = PermissionSnapshot(
            notifications: notifState,
            camera: cameraState,
            microphone: micState,
            photos: photosState,
            location: locationState
        )
    }

    func requestNotificationPermission() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
            await refreshPermissions()
            if granted {
                UIApplication.shared.registerForRemoteNotifications()
            }
            return granted
        } catch {
            await refreshPermissions()
            return false
        }
    }

    func maybePresentFirstOpenPermissionsSheet() {
        guard hasAccounts, !hasSeenPermissionsSheet else { return }
        Task {
            await refreshPermissions()
            if permissions.notifications == .notDetermined {
                hasSeenPermissionsSheet = true
                AppRouter.shared.presentSheet(.permissionsPrompt)
            } else {
                hasSeenPermissionsSheet = true
            }
        }
    }

    // MARK: - Formatting Helpers

    func snippet(for message: MessageItem) -> String {
        switch message.content {
        case .text(let text): return text
        case .attachment(_, let filename, let mime, _, _, _):
            if let mime, mime.hasPrefix("image/") { return "Photo" }
            if let mime, mime.hasPrefix("video/") { return "Video" }
            return filename ?? "Attachment"
        case .voiceNote: return "Voice message"
        case .location: return "Location"
        case .linkPreview(let url): return url
        case .invitation(let channel, _): return "Invitation to \(channel)"
        case .call(let summary, _, _, _, _): return summary
        }
    }

    private func formatLastActivity(_ activity: LastChatActivity?, isGroup: Bool) -> (String, Bool) {
        guard let activity else { return ("No messages yet", false) }
        switch activity {
        case .message(let text, let direction, let sender):
            let cleaned = text.hasPrefix("geo:") ? "Location" : text
            if isGroup, let sender, !sender.isEmpty, direction == .incoming {
                return ("\(sender): \(cleaned)", false)
            }
            return (cleaned, direction == .outgoing)
        case .attachment(_, let direction, let sender):
            let label = "Attachment"
            if isGroup, let sender, !sender.isEmpty, direction == .incoming {
                return ("\(sender): \(label)", false)
            }
            return (label, direction == .outgoing)
        case .invitation(_, let direction, _):
            return ("Group invitation", direction == .outgoing)
        case .call(let summary, let direction, _):
            return (summary, direction == .outgoing)
        }
    }

    private func parseGeoURI(_ text: String) -> (lat: Double, lon: Double)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("geo:") else { return nil }
        let coords = trimmed.dropFirst(4).split(separator: ";").first ?? ""
        let parts = coords.split(separator: ",")
        guard parts.count >= 2,
              let lat = Double(parts[0]),
              let lon = Double(parts[1]) else {
            return nil
        }
        return (lat, lon)
    }

    private func extractReplyPrefix(from text: String) -> (reply: String?, body: String) {
        let lines = text.components(separatedBy: "\n")
        guard lines.count >= 2, lines[0].hasPrefix("> ") else {
            return (nil, text)
        }
        let quoted = String(lines[0].dropFirst(2))
        let remaining = lines.dropFirst().joined(separator: "\n")
        return (quoted, remaining)
    }
}
