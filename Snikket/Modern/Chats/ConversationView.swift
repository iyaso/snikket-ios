//
// ConversationView.swift
//
// Modern Telegram/Apple-native Conversation screen:
// grouped bubbles, date separators, swipe-to-reply, emoji reactions,
// voice notes, photo/video/file/location attachments, tap-to-retry failed messages,
// silent OMEMO encryption, and Liquid Glass composer bar.
//

import MapKit
import PhotosUI
import SwiftUI
import TigaseSwift
import UniformTypeIdentifiers

struct ConversationView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router

    let key: ChatKey

    @State private var draftText = ""
    @State private var replyingTo: MessageItem?
    @State private var showLocationPicker = false
    @State private var showFileImporter = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isUploading = false
    @State private var uploadError: String?
    @State private var voiceRecorder = VoiceNoteRecorder()
    @State private var audioPlayer = VoiceNoteAudioPlayer.shared

    private var messages: [MessageItem] {
        store.messagesByChat[key.id] ?? []
    }

    private var chatSummary: ChatSummary? {
        store.chats.first(where: { $0.key == key })
    }

    private var title: String {
        chatSummary?.title ?? PEPDisplayNameModule.getDisplayName(account: BareJID(key.account), for: BareJID(key.jid))
    }

    private var subtitle: String {
        if chatSummary?.isTyping == true { return "typing…" }
        if key.kind != .direct { return "Group" }
        return (chatSummary?.presence ?? .offline).label
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            let prev = index > 0 ? messages[index - 1] : nil
                            let next = index + 1 < messages.count ? messages[index + 1] : nil

                            if shouldShowDateDivider(previous: prev, current: message) {
                                DateDividerPill(date: message.timestamp)
                                    .padding(.vertical, 10)
                            }

                            let groupedWithPrev = isGrouped(prev, message)
                            let groupedWithNext = isGrouped(message, next)

                            MessageBubbleRow(
                                message: message,
                                chatKey: key,
                                isGroupChat: key.kind != .direct,
                                isFirstInGroup: !groupedWithPrev,
                                isLastInGroup: !groupedWithNext,
                                isDownloading: store.downloadingAttachmentIds.contains(message.id),
                                audioPlayer: audioPlayer,
                                onReply: {
                                    withAnimation(.snappy) { replyingTo = message }
                                },
                                onReact: { emoji in
                                    withAnimation(.snappy) { store.toggleReaction(emoji, on: message.id, in: key) }
                                },
                                onRetry: {
                                    store.retryFailedMessage(message, in: key)
                                },
                                onDelete: {
                                    withAnimation(.snappy) { store.removeMessage(id: message.id, in: key) }
                                },
                                onDownloadAttachment: {
                                    store.downloadAttachment(messageId: message.id, in: key, force: true)
                                },
                                onOpenMedia: { payload in
                                    router.presentSheet(.mediaViewer(payload))
                                }
                            )
                            .id(message.id)
                            .padding(.top, groupedWithPrev ? 2 : 8)
                        }

                        Color.clear
                            .frame(height: 8)
                            .id("bottom-anchor")
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(SnikketTheme.chatCanvas.ignoresSafeArea())
                .onChange(of: messages.last?.id) { _, _ in
                    withAnimation(.smooth(duration: 0.25)) {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
                .onAppear {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }

            composerContainer
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button {
                    router.push(.chatDetails(key))
                } label: {
                    HStack(spacing: 9) {
                        AvatarBadgeView(
                            displayName: title,
                            seed: key.jid,
                            image: store.avatarImage(account: key.account, jid: key.jid),
                            isGroup: key.kind != .direct,
                            presence: chatSummary?.presence ?? .offline,
                            size: 32
                        )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(subtitle)
                                .font(.caption2)
                                .foregroundStyle(chatSummary?.isTyping == true ? SnikketTheme.accent : .secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                if key.kind == .direct && CallManager.isAvailable {
                    Button {
                        startCall(video: false)
                    } label: {
                        Image(systemName: "phone.fill")
                    }
                    .accessibilityLabel("Voice Call")

                    Button {
                        startCall(video: true)
                    } label: {
                        Image(systemName: "video.fill")
                    }
                    .accessibilityLabel("Video Call")
                }

                Button {
                    router.push(.chatDetails(key))
                } label: {
                    Image(systemName: "info.circle")
                }
                .accessibilityLabel("Chat Details")
            }
        }
        .task(id: key.id) {
            let accountJid = BareJID(key.account)
            let peerJid = BareJID(key.jid)
            Task.detached(priority: .utility) {
                SilentOMEMOManager.prepareSilentEncryption(account: accountJid, peer: peerJid)
            }
            store.loadMessages(for: key)
            store.markChatAsRead(key)
            router.markChatVisible(key)
        }
        .onDisappear {
            if router.visibleChat == key {
                router.markChatVisible(nil)
            }
            voiceRecorder.stopAndDiscard()
            audioPlayer.stop()
        }
        .sheet(isPresented: $showLocationPicker) {
            LocationPickerSheet { lat, lon in
                store.sendLocation(latitude: lat, longitude: lon, in: key)
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            Task { await handleSelectedFile(url) }
        }
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            selectedPhotoItem = nil
            Task { await handleSelectedPhoto(item) }
        }
        .alert("Upload Error", isPresented: Binding(
            get: { uploadError != nil },
            set: { if !$0 { uploadError = nil } }
        )) {
            Button("OK", role: .cancel) { uploadError = nil }
        } message: {
            Text(uploadError ?? "")
        }
    }

    // MARK: - Composer Bar

    private var composerContainer: some View {
        VStack(spacing: 6) {
            if let replyingTo {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(SnikketTheme.accent)
                        .frame(width: 3, height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(replyingTo.isOutgoing ? "Replying to yourself" : "Replying to \(replyingTo.senderName ?? title)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SnikketTheme.accent)
                        Text(store.snippet(for: replyingTo))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        withAnimation(.snappy) { self.replyingTo = nil }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if voiceRecorder.isRecording {
                recordingBar
            } else {
                standardInputBar
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var standardInputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                PhotosPicker(selection: $selectedPhotoItem, matching: .any(of: [.images, .videos])) {
                    Label("Photo or Video", systemImage: "photo.on.rectangle")
                }
                Button {
                    showFileImporter = true
                } label: {
                    Label("File", systemImage: "doc")
                }
                Button {
                    showLocationPicker = true
                } label: {
                    Label("Location", systemImage: "location.fill")
                }
            } label: {
                Image(systemName: isUploading ? "arrow.up.circle" : "plus.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(SnikketTheme.accent)
                    .symbolEffect(.pulse, isActive: isUploading)
            }
            .disabled(isUploading)
            .accessibilityLabel("Attach media or location")

            TextField("Message", text: $draftText, axis: .vertical)
                .lineLimit(1...6)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(SnikketTheme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityIdentifier("conversation.composer")

            if !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    let text = draftText
                    let reply = replyingTo
                    draftText = ""
                    replyingTo = nil
                    store.sendTextMessage(text, in: key, replyingTo: reply)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(SnikketTheme.accent)
                }
                .accessibilityLabel("Send message")
                .transition(.scale.combined(with: .opacity))
            } else {
                Button {
                    Task { await voiceRecorder.startRecording() }
                } label: {
                    Image(systemName: "mic.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(SnikketTheme.accent)
                }
                .accessibilityLabel("Record voice note")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: draftText.isEmpty)
    }

    private var recordingBar: some View {
        HStack(spacing: 12) {
            Button(role: .destructive) {
                withAnimation(.snappy) { voiceRecorder.stopAndDiscard() }
            } label: {
                Image(systemName: "trash.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.red)
            }
            .accessibilityLabel("Cancel recording")

            HStack(spacing: 8) {
                Circle()
                    .fill(.red)
                    .frame(width: 10, height: 10)
                Text("Recording")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(Duration.seconds(voiceRecorder.elapsedSeconds), format: .time(pattern: .minuteSecond))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(SnikketTheme.surfaceSecondary, in: Capsule())

            Button {
                if let url = voiceRecorder.stopAndReturnFile() {
                    Task { await uploadFile(url: url, mimeType: "audio/mp4", filename: url.lastPathComponent) }
                }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(SnikketTheme.accent)
            }
            .accessibilityLabel("Send voice note")
        }
    }

    // MARK: - Helpers

    private func shouldShowDateDivider(previous: MessageItem?, current: MessageItem) -> Bool {
        guard let previous else { return true }
        return !Calendar.current.isDate(previous.timestamp, inSameDayAs: current.timestamp)
    }

    private func isGrouped(_ a: MessageItem?, _ b: MessageItem?) -> Bool {
        guard let a, let b else { return false }
        guard a.isOutgoing == b.isOutgoing, a.senderName == b.senderName else { return false }
        return abs(b.timestamp.timeIntervalSince(a.timestamp)) < 180
    }

    private func startCall(video: Bool) {
        CallOverlayModel.shared.startOutgoingCall(account: key.account, peer: key.jid, video: video)
    }

    private func handleSelectedPhoto(_ item: PhotosPickerItem) async {
        isUploading = true
        defer { isUploading = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("media-\(UUID().uuidString).\(ext)")
            try data.write(to: tmp)
            try await MediaUploadCoordinator.uploadAndSend(fileURL: tmp, mimeType: mime, filename: tmp.lastPathComponent, in: key)
            store.loadMessages(for: key)
        } catch {
            uploadError = error.localizedDescription
        }
    }

    private func handleSelectedFile(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension
        let utType = UTType(filenameExtension: ext)
        let mime = utType?.preferredMIMEType ?? "application/octet-stream"
        await uploadFile(url: url, mimeType: mime, filename: url.lastPathComponent)
    }

    private func uploadFile(url: URL, mimeType: String, filename: String) async {
        isUploading = true
        defer { isUploading = false }
        do {
            try await MediaUploadCoordinator.uploadAndSend(fileURL: url, mimeType: mimeType, filename: filename, in: key)
            store.loadMessages(for: key)
        } catch {
            uploadError = error.localizedDescription
        }
    }
}

// MARK: - Date Divider Pill

private struct DateDividerPill: View {
    let date: Date

    private var label: String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .snikketGlassSurface(in: Capsule())
    }
}

// MARK: - Message Bubble Row (with Swipe-to-Reply, Reactions, Retry)

private struct MessageBubbleRow: View {
    let message: MessageItem
    let chatKey: ChatKey
    let isGroupChat: Bool
    let isFirstInGroup: Bool
    let isLastInGroup: Bool
    let isDownloading: Bool
    let audioPlayer: VoiceNoteAudioPlayer
    let onReply: () -> Void
    let onReact: (String) -> Void
    let onRetry: () -> Void
    let onDelete: () -> Void
    let onDownloadAttachment: () -> Void
    let onOpenMedia: (MediaViewerPayload) -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var didTriggerReplyHaptic = false

    private static let quickEmojis = ["👍", "❤️", "😂", "😮", "😢", "🙏"]

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if message.isOutgoing {
                Spacer(minLength: 48)
            }

            ZStack(alignment: .leading) {
                if dragOffset > 12 {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.subheadline)
                        .foregroundStyle(SnikketTheme.accent)
                        .opacity(min(1, Double(dragOffset - 12) / 36.0))
                        .offset(x: -28)
                }

                VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
                    bubbleBody
                        .contextMenu {
                            Section("React") {
                                ForEach(Self.quickEmojis, id: \.self) { emoji in
                                    Button(emoji) { onReact(emoji) }
                                }
                            }
                            Button { onReply() } label: {
                                Label("Reply", systemImage: "arrowshape.turn.up.left")
                            }
                            if case .text(let body) = message.content {
                                Button {
                                    UIPasteboard.general.string = body
                                } label: {
                                    Label("Copy Text", systemImage: "doc.on.doc")
                                }
                            }
                            if message.isError {
                                Button { onRetry() } label: {
                                    Label("Retry Sending", systemImage: "arrow.clockwise")
                                }
                            }
                            Divider()
                            Button(role: .destructive) { onDelete() } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }

                    if !message.reactions.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(message.reactions.sorted(by: { $0.key < $1.key }), id: \.key) { emoji, count in
                                Button {
                                    onReact(emoji)
                                } label: {
                                    Text(count > 1 ? "\(emoji) \(count)" : emoji)
                                        .font(.caption)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(SnikketTheme.surfaceSecondary, in: Capsule())
                                        .overlay(Capsule().strokeBorder(SnikketTheme.accent.opacity(0.35), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if message.isError {
                        if message.isOutgoing {
                            Button(action: onRetry) {
                                Label(
                                    message.errorDescription ?? "Not sent — Tap to retry",
                                    systemImage: "exclamationmark.circle.fill"
                                )
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Label(
                                message.errorDescription ?? "Could not decrypt message",
                                systemImage: "lock.slash"
                            )
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .offset(x: dragOffset)
                .gesture(
                    DragGesture(minimumDistance: 16)
                        .onChanged { value in
                            guard value.translation.width > 0,
                                  abs(value.translation.width) > abs(value.translation.height) else {
                                return
                            }
                            let clamped = min(64, value.translation.width * 0.65)
                            dragOffset = clamped
                            if clamped > 42 && !didTriggerReplyHaptic {
                                didTriggerReplyHaptic = true
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                        }
                        .onEnded { _ in
                            if dragOffset > 42 {
                                onReply()
                            }
                            didTriggerReplyHaptic = false
                            withAnimation(.snappy) { dragOffset = 0 }
                        }
                )
            }

            if !message.isOutgoing {
                Spacer(minLength: 48)
            }
        }
    }

    private var bubbleShape: UnevenRoundedRectangle {
        let big = SnikketTheme.Radius.bubble
        let small = SnikketTheme.Radius.bubbleTail
        if message.isOutgoing {
            return UnevenRoundedRectangle(
                topLeadingRadius: big,
                bottomLeadingRadius: big,
                bottomTrailingRadius: isLastInGroup ? small : big,
                topTrailingRadius: isFirstInGroup ? big : small,
                style: .continuous
            )
        } else {
            return UnevenRoundedRectangle(
                topLeadingRadius: isFirstInGroup ? big : small,
                bottomLeadingRadius: isLastInGroup ? small : big,
                bottomTrailingRadius: big,
                topTrailingRadius: big,
                style: .continuous
            )
        }
    }

    private var bubbleBody: some View {
        VStack(alignment: .leading, spacing: 5) {
            if isGroupChat && !message.isOutgoing && isFirstInGroup, let sender = message.senderName {
                Text(sender)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SnikketTheme.accent)
            }

            if let replyPreview = message.replyPreview {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(message.isOutgoing ? Color.white.opacity(0.75) : SnikketTheme.accent)
                        .frame(width: 2.5)
                    Text(replyPreview)
                        .font(.caption)
                        .foregroundStyle(message.isOutgoing ? .white.opacity(0.88) : .secondary)
                        .lineLimit(2)
                }
                .padding(.vertical, 3)
                .padding(.horizontal, 6)
                .background(
                    (message.isOutgoing ? Color.white.opacity(0.14) : Color.primary.opacity(0.05)),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            }

            contentView

            HStack(spacing: 4) {
                Spacer(minLength: 0)
                Text(message.timestamp, format: .dateTime.hour().minute())
                    .font(.caption2)
                    .foregroundStyle(message.isOutgoing ? .white.opacity(0.76) : .secondary)

                if message.isOutgoing {
                    statusGlyph
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            bubbleShape.fill(message.isOutgoing ? SnikketTheme.outgoingBubble : SnikketTheme.incomingBubble)
        )
    }

    @ViewBuilder
    private var contentView: some View {
        switch message.content {
        case .text(let text):
            Text(text)
                .font(.body)
                .foregroundStyle(message.isOutgoing ? .white : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

        case .attachment(let url, let filename, let mime, let size, let localURL, let state):
            attachmentView(url: url, filename: filename, mime: mime, size: size, localURL: localURL, state: state)

        case .voiceNote(_, let localURL, _):
            voiceNoteView(localURL: localURL)

        case .location(let lat, let lon, _):
            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            Map(initialPosition: .region(MKCoordinateRegion(
                center: coord,
                span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008)
            )), interactionModes: []) {
                Marker("Shared Location", coordinate: coord)
                    .tint(SnikketTheme.accent)
            }
            .frame(width: 220, height: 136)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onTapGesture {
                if let url = URL(string: "http://maps.apple.com/?ll=\(lat),\(lon)") {
                    UIApplication.shared.open(url)
                }
            }

        case .linkPreview(let url):
            if let destination = URL(string: url) {
                Link(destination: destination) {
                    Label(url, systemImage: "link")
                        .font(.subheadline)
                        .foregroundStyle(message.isOutgoing ? .white : SnikketTheme.accent)
                        .lineLimit(2)
                }
            } else {
                Label(url, systemImage: "link")
                    .font(.subheadline)
                    .foregroundStyle(message.isOutgoing ? .white : SnikketTheme.accent)
                    .lineLimit(2)
            }

        case .invitation(let channelJid, let inviter):
            VStack(alignment: .leading, spacing: 4) {
                Label("Group Invitation", systemImage: "person.3.fill")
                    .font(.subheadline.weight(.semibold))
                Text("\(inviter) invited you to \(channelJid)")
                    .font(.caption)
            }
            .foregroundStyle(message.isOutgoing ? .white : .primary)

        case .call(let summary, let isVideo, let successful, _, _):
            let isMissedIncoming = !message.isOutgoing && !successful
            Button {
                CallOverlayModel.shared.startOutgoingCall(account: message.account, peer: message.jid, video: isVideo)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: isVideo ? "video.fill" : (isMissedIncoming ? "phone.arrow.down.left.fill" : (message.isOutgoing ? "phone.arrow.up.right.fill" : "phone.arrow.down.left.fill")))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isMissedIncoming ? .red : (message.isOutgoing ? .white : SnikketTheme.accent))
                        .frame(width: 30, height: 30)
                        .background(
                            (isMissedIncoming ? Color.red.opacity(0.14) : (message.isOutgoing ? Color.white.opacity(0.18) : SnikketTheme.accent.opacity(0.12))),
                            in: Circle()
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isMissedIncoming ? .red : (message.isOutgoing ? .white : .primary))
                        Text("Tap to call back")
                            .font(.caption2)
                            .foregroundStyle(message.isOutgoing ? .white.opacity(0.75) : .secondary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func attachmentView(url: String, filename: String?, mime: String?, size: Int?, localURL: URL?, state: Int) -> some View {
        let inferredMime = DownloadManager.inferMimeType(mimeType: mime, filename: filename, urlString: url, localURL: localURL)
        let lowerMime = inferredMime?.lowercased() ?? ""
        let isImage = lowerMime.hasPrefix("image/")
        let isVideo = lowerMime.hasPrefix("video/")
        let attachmentState = ChatAttachmentAppendix.State(rawValue: state) ?? .new
        let decodedImage: UIImage? = localURL.flatMap { UIImage(contentsOfFile: $0.path) }
        let displayTitle = filename ?? (isImage ? "Photo" : (isVideo ? "Video" : "Attachment"))

        Button {
            if localURL == nil {
                onDownloadAttachment()
            }
            onOpenMedia(MediaViewerPayload(
                id: message.id,
                title: displayTitle,
                subtitle: nil,
                localURL: localURL,
                remoteURL: URL(string: url),
                mimeType: inferredMime,
                chatKey: chatKey
            ))
        } label: {
            if let uiImage = decodedImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 240, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                HStack(spacing: 10) {
                    if isDownloading {
                        ProgressView()
                            .tint(message.isOutgoing ? .white : SnikketTheme.accent)
                            .frame(width: 28, height: 28)
                    } else {
                        Image(systemName: isVideo ? "play.rectangle.fill" : (isImage ? "photo.fill" : (localURL == nil ? "arrow.down.circle.fill" : "doc.fill")))
                            .font(.title2)
                            .foregroundStyle(message.isOutgoing ? .white : SnikketTheme.accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(message.isOutgoing ? .white : .primary)
                            .lineLimit(1)
                        if let subtitle = attachmentSubtitle(size: size, localURL: localURL, state: attachmentState) {
                            Text(subtitle)
                                .font(.caption2)
                                .foregroundStyle(message.isOutgoing ? .white.opacity(0.78) : .secondary)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .buttonStyle(.plain)
    }

    private func attachmentSubtitle(size: Int?, localURL: URL?, state: ChatAttachmentAppendix.State) -> String? {
        let formattedSize: String? = (size != nil && size! > 0)
            ? ByteCountFormatter.string(fromByteCount: Int64(size!), countStyle: .file)
            : nil
        if isDownloading {
            return formattedSize.map { "\($0) · Downloading…" } ?? "Downloading…"
        }
        if localURL != nil {
            return formattedSize
        }
        switch state {
        case .tooBig:
            return formattedSize.map { "\($0) · Tap to download" } ?? "Tap to download"
        case .error:
            return "Download failed · Tap to retry"
        case .gone:
            return "File no longer available"
        default:
            return formattedSize.map { "\($0) · Tap to download" } ?? "Tap to download"
        }
    }

    private func voiceNoteView(localURL: URL?) -> some View {
        let isPlaying = audioPlayer.playingMessageId == message.id
        return HStack(spacing: 10) {
            Button {
                if let localURL {
                    audioPlayer.togglePlay(messageId: message.id, localURL: localURL)
                } else {
                    onDownloadAttachment()
                }
            } label: {
                if localURL == nil && isDownloading {
                    ProgressView()
                        .tint(message.isOutgoing ? .white : SnikketTheme.accent)
                        .frame(width: 28, height: 28)
                } else {
                    Image(systemName: localURL == nil ? "arrow.down.circle.fill" : (isPlaying ? "pause.circle.fill" : "play.circle.fill"))
                        .font(.title)
                        .foregroundStyle(message.isOutgoing ? .white : SnikketTheme.accent)
                }
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: isPlaying ? audioPlayer.progress : 0)
                    .tint(message.isOutgoing ? .white : SnikketTheme.accent)
                    .frame(width: 140)
                Text(localURL == nil ? (isDownloading ? "Downloading voice note…" : "Tap to download") : (isPlaying ? "Playing voice note" : "Voice message"))
                    .font(.caption2)
                    .foregroundStyle(message.isOutgoing ? .white.opacity(0.8) : .secondary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusGlyph: some View {
        if message.isError {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.yellow)
        } else if message.isUnsent {
            Image(systemName: "clock")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.75))
        } else if message.isRead || message.isDelivered {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.9))
        } else {
            Image(systemName: "checkmark")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.75))
        }
    }
}
