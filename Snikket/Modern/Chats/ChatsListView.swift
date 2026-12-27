//
// ChatsListView.swift
//
// Modern Telegram/Apple-native Chats list with filter chips, live search,
// swipe actions, Liquid Glass accents, and adaptive iPad NavigationSplitView.
//

import SwiftUI

struct ChatsListView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var bindableStore = store

        List {
            if store.overallConnectionPhase != .connected && store.hasAccounts {
                connectionBanner
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            filterBar
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 8, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            if store.filteredChats.isEmpty {
                emptyState
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(store.filteredChats) { chat in
                    Button {
                        router.openChat(chat.key, isRegularWidth: sizeClass == .regular)
                    } label: {
                        ChatListRowView(
                            chat: chat,
                            avatar: store.avatarImage(account: chat.key.account, jid: chat.key.jid),
                            isSelected: sizeClass == .regular && router.splitSelectedChat == chat.key
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            withAnimation(.snappy) { store.togglePin(chat.key) }
                        } label: {
                            Label(chat.isPinned ? "Unpin" : "Pin", systemImage: chat.isPinned ? "pin.slash" : "pin")
                        }
                        .tint(.indigo)

                        if chat.unreadCount > 0 {
                            Button {
                                store.markChatAsRead(chat.key)
                            } label: {
                                Label("Read", systemImage: "checkmark.message")
                            }
                            .tint(SnikketTheme.accent)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            withAnimation(.snappy) { store.closeChat(chat.key) }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }

                        Button {
                            withAnimation(.snappy) { store.toggleArchive(chat.key) }
                        } label: {
                            Label(chat.isArchived ? "Unarchive" : "Archive", systemImage: chat.isArchived ? "tray.and.arrow.up" : "archivebox")
                        }
                        .tint(.gray)

                        Button {
                            store.toggleMute(chat.key)
                        } label: {
                            Label(chat.isMuted ? "Unmute" : "Mute", systemImage: chat.isMuted ? "bell" : "bell.slash")
                        }
                        .tint(.orange)
                    }
                    .contextMenu {
                        Button {
                            store.togglePin(chat.key)
                        } label: {
                            Label(chat.isPinned ? "Unpin" : "Pin Chat", systemImage: chat.isPinned ? "pin.slash" : "pin")
                        }
                        Button {
                            store.toggleMute(chat.key)
                        } label: {
                            Label(chat.isMuted ? "Unmute Notifications" : "Mute Notifications", systemImage: chat.isMuted ? "bell" : "bell.slash")
                        }
                        Button {
                            store.toggleArchive(chat.key)
                        } label: {
                            Label(chat.isArchived ? "Unarchive" : "Archive", systemImage: "archivebox")
                        }
                        Divider()
                        Button(role: .destructive) {
                            store.closeChat(chat.key)
                        } label: {
                            Label("Delete Chat", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $bindableStore.searchQuery, prompt: "Search chats")
        .refreshable {
            store.refreshAll()
        }
        .navigationTitle("Chats")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    router.presentSheet(.inviteFriend)
                } label: {
                    Image(systemName: "qrcode")
                }
                .accessibilityLabel("Invite a Friend")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    router.push(.globalSearch, on: .chats)
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("Search All Messages")

                Button {
                    router.presentSheet(.startChat)
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("New Chat")
            }
        }
    }

    private var connectionBanner: some View {
        HStack(spacing: 8) {
            if store.overallConnectionPhase == .connecting {
                ProgressView().controlSize(.small)
            } else {
                Circle()
                    .fill(store.overallConnectionPhase.color)
                    .frame(width: 8, height: 8)
            }
            Text(store.overallConnectionPhase.label)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .snikketGlassSurface(in: Capsule())
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            SnikketGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(ChatFilter.allCases) { filter in
                        let selected = store.activeFilter == filter
                        Button {
                            withAnimation(.snappy) {
                                store.activeFilter = filter
                            }
                        } label: {
                            Text(filter.rawValue)
                                .font(.subheadline.weight(selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .white : .primary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background {
                                    if selected {
                                        Capsule().fill(SnikketTheme.accent)
                                    } else {
                                        Capsule().fill(SnikketTheme.surfaceSecondary)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let title: String = {
            switch store.activeFilter {
            case .all: return "No Conversations Yet"
            case .unread: return "All Caught Up"
            case .groups: return "No Group Chats"
            case .archived: return "No Archived Chats"
            }
        }()

        let desc: String = {
            switch store.activeFilter {
            case .all: return "Start a conversation or invite a friend to join your server."
            case .unread: return "You have no unread messages."
            case .groups: return "Join a group chat or accept an invite to see it here."
            case .archived: return "Swipe left on any conversation to archive it."
            }
        }()

        VStack(spacing: 16) {
            ContentUnavailableView(
                title,
                systemImage: store.activeFilter == .unread ? "checkmark.circle" : "bubble.left.and.bubble.right",
                description: Text(desc)
            )
            if store.activeFilter == .all {
                HStack(spacing: 12) {
                    Button {
                        router.presentSheet(.startChat)
                    } label: {
                        Label("New Chat", systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.semibold))
                    }
                    .snikketPrimaryButtonStyle()

                    Button {
                        router.presentSheet(.inviteFriend)
                    } label: {
                        Label("Invite Friend", systemImage: "qrcode")
                            .font(.subheadline.weight(.semibold))
                    }
                    .snikketSecondaryButtonStyle()
                }
            }
        }
        .padding(.vertical, 40)
    }
}

// MARK: - Chat List Row

private struct ChatListRowView: View {
    let chat: ChatSummary
    let avatar: UIImage?
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            AvatarBadgeView(
                displayName: chat.title,
                seed: chat.key.jid,
                image: avatar,
                isGroup: chat.isGroup,
                presence: chat.presence,
                size: 52
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if chat.isGroup {
                        Image(systemName: "person.2.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(chat.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if chat.isMuted {
                        Image(systemName: "bell.slash.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Text(formattedTimestamp(chat.timestamp))
                        .font(.caption)
                        .foregroundStyle(chat.unreadCount > 0 ? SnikketTheme.accent : .secondary)
                }

                HStack(alignment: .center, spacing: 6) {
                    Group {
                        if chat.isTyping {
                            Text("typing…")
                                .foregroundStyle(SnikketTheme.accent)
                                .italic()
                        } else if chat.lastOutgoing {
                            Text("You: \(chat.subtitle)")
                                .foregroundStyle(.secondary)
                        } else {
                            Text(chat.subtitle)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.subheadline)
                    .lineLimit(2)

                    Spacer(minLength: 6)

                    if chat.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if chat.unreadCount > 0 {
                        Text(chat.unreadCount, format: .number)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(chat.isMuted ? Color.secondary : SnikketTheme.accent, in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, isSelected ? 8 : 0)
        .background(isSelected ? SnikketTheme.accent.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }

    private func formattedTimestamp(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        } else if cal.isDateInYesterday(date) {
            return "Yesterday"
        } else if let weekAgo = cal.date(byAdding: .day, value: -6, to: Date()), date > weekAgo {
            return date.formatted(.dateTime.weekday(.abbreviated))
        } else {
            return date.formatted(date: .numeric, time: .omitted)
        }
    }
}
