//
// ShareViewController.swift
//
// Modernized SwiftUI Share Extension for Snikket (iOS 17+).
// Uses UniformTypeIdentifiers (UTType) instead of deprecated MobileCoreServices,
// preserves Keychain account lookup, TLS 1.3 (OpenSSLSocketTLSProcessor),
// XEP-0363 HTTP File Upload, and shared App Group upload caching.
//

import Foundation
import Observation
import Security
import Shared
import SwiftUI
import TigaseSwift
import UIKit
import UniformTypeIdentifiers

// MARK: - Share Extension View Controller Host

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private var model: ShareExtensionModel?

    override func viewDidLoad() {
        super.viewDidLoad()

        let shareModel = ShareExtensionModel(extensionContext: extensionContext)
        self.model = shareModel

        let rootView = ModernShareSheetView(
            model: shareModel,
            onCancel: { [weak self] in
                shareModel.disconnect()
                self?.extensionContext?.cancelRequest(withError: ShareExtensionError.cancelled)
            },
            onComplete: { [weak self] in
                shareModel.disconnect()
                self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            }
        )

        let hosting = UIHostingController(rootView: rootView)
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        hosting.didMove(toParent: self)
    }

    // Backwards compatibility stubs for legacy storyboard view controllers if referenced
    var account: String?
    var recipients: [JID] = []
    func accountSelection(account: String) { self.account = account }
    func recipientsChanged(_ recipients: [JID]) { self.recipients = recipients }
}

// MARK: - Share Extension Model

enum ShareExtensionError: LocalizedError {
    case cancelled
    case firstRun
    case unsupportedUpload
    case fileTooBig
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return "Cancelled"
        case .firstRun: return "Please open Snikket once before sharing."
        case .unsupportedUpload: return "Your server does not support HTTP file uploads."
        case .fileTooBig: return "The selected file is larger than your server allows."
        case .failed(let message): return message
        }
    }
}

struct ShareRecipient: Identifiable, Hashable {
    let jid: String
    let name: String
    var id: String { jid }
}

enum SharedPayload {
    case none
    case text(String)
    case webURL(URL)
    case file(url: URL, mimeType: String, filename: String)
}

@MainActor
@Observable
final class ShareExtensionModel {
    var accounts: [String] = []
    var selectedAccount: String?
    var recipients: [ShareRecipient] = []
    var selectedRecipientJids: Set<String> = []
    var searchText = ""
    var caption = ""
    var payloadSummary = "Preparing content…"
    var isConnected = false
    var isConnecting = false
    var isSending = false
    var errorMessage: String?

    private weak var extensionContext: NSExtensionContext?
    private var payload: SharedPayload = .none
    private var xmppClient: XMPPClient?
    private var eventHandler: ShareXMPPEventHandler?
    private let sharedDefaults = UserDefaults(suiteName: "group.snikket.share")

    var filteredRecipients: [ShareRecipient] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return recipients }
        return recipients.filter {
            $0.name.lowercased().contains(q) || $0.jid.lowercased().contains(q)
        }
    }

    var canSend: Bool {
        selectedAccount != nil && isConnected && !selectedRecipientJids.isEmpty && !isSending
    }

    init(extensionContext: NSExtensionContext?) {
        self.extensionContext = extensionContext
    }

    func loadInitialState() async {
        let dbURL = DBConnection.mainDbURL()
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            errorMessage = ShareExtensionError.firstRun.localizedDescription
            return
        }

        accounts = fetchActiveAccountsFromKeychain()
        await extractSharedPayload()

        if let first = accounts.first {
            selectAccount(first)
        } else {
            errorMessage = "Sign in to Snikket first to share items."
        }
    }

    func selectAccount(_ account: String) {
        disconnect()
        selectedAccount = account
        selectedRecipientJids.removeAll()
        recipients.removeAll()
        errorMessage = nil

        guard let password = fetchAccountPassword(for: account) else {
            errorMessage = "Could not load credentials for \(account)."
            return
        }

        isConnecting = true
        SocketConnector.tlsProcessorFactory = { OpenSSLSocketTLSProcessor() }

        let client = XMPPClient()
        _ = client.modulesManager.register(AuthModule())
        _ = client.modulesManager.register(StreamFeaturesModule())
        _ = client.modulesManager.register(SaslModule())
        _ = client.modulesManager.register(ResourceBinderModule())
        _ = client.modulesManager.register(SessionEstablishmentModule())
        _ = client.modulesManager.register(DiscoveryModule())
        client.modulesManager.register(PresenceModule()).initialPresence = false
        _ = client.modulesManager.register(MessageModule())
        _ = client.modulesManager.register(RosterModule())
        _ = client.modulesManager.register(HttpFileUploadModule())

        let handler = ShareXMPPEventHandler(
            onConnected: { [weak self] in
                Task { @MainActor in
                    self?.isConnecting = false
                    self?.isConnected = true
                }
            },
            onRosterItem: { [weak self] item in
                Task { @MainActor in
                    let jidStr = item.jid.bareJid.stringValue
                    let display = item.name?.isEmpty == false ? item.name! : jidStr
                    if let idx = self?.recipients.firstIndex(where: { $0.jid == jidStr }) {
                        self?.recipients[idx] = ShareRecipient(jid: jidStr, name: display)
                    } else {
                        self?.recipients.append(ShareRecipient(jid: jidStr, name: display))
                        self?.recipients.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    }
                }
            },
            onDisconnected: { [weak self] in
                Task { @MainActor in
                    self?.isConnecting = false
                    self?.isConnected = false
                }
            }
        )
        self.eventHandler = handler
        client.eventBus.register(
            handler: handler,
            for: SessionEstablishmentModule.SessionEstablishmentSuccessEvent.TYPE,
            RosterModule.ItemUpdatedEvent.TYPE,
            SocketConnector.DisconnectedEvent.TYPE
        )
        self.xmppClient = client

        client.connectionConfiguration.setUserJID(BareJID(account))
        client.connectionConfiguration.setUserPassword(password)
        client.login()
    }

    func toggleRecipient(_ jid: String) {
        if selectedRecipientJids.contains(jid) {
            selectedRecipientJids.remove(jid)
        } else {
            selectedRecipientJids.insert(jid)
        }
    }

    func send(completion: @escaping () -> Void) async {
        guard let client = xmppClient, isConnected, !selectedRecipientJids.isEmpty else { return }
        isSending = true
        errorMessage = nil

        let targetJids = selectedRecipientJids.map { JID(BareJID($0)) }
        let noteText = caption.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            switch payload {
            case .file(let localURL, let mimeType, let filename):
                let remoteURL = try await uploadFile(client: client, localURL: localURL, mimeType: mimeType, filename: filename)
                cacheUploadedFileIfEnabled(localURL: localURL, remoteURL: remoteURL, mimeType: mimeType, targets: targetJids)
                for recipient in targetJids {
                    if !noteText.isEmpty {
                        let msg = Message()
                        msg.type = .chat
                        msg.to = recipient
                        msg.body = noteText
                        client.context.writer?.write(msg)
                    }
                    let attachmentMsg = Message()
                    attachmentMsg.type = .chat
                    attachmentMsg.to = recipient
                    attachmentMsg.oob = remoteURL.absoluteString
                    attachmentMsg.body = remoteURL.absoluteString
                    client.context.writer?.write(attachmentMsg)
                }

            case .webURL(let url):
                let body = noteText.isEmpty ? url.absoluteString : "\(noteText)\n\(url.absoluteString)"
                for recipient in targetJids {
                    let msg = Message()
                    msg.type = .chat
                    msg.to = recipient
                    msg.body = body
                    client.context.writer?.write(msg)
                }

            case .text(let sharedText):
                let body = noteText.isEmpty ? sharedText : "\(noteText)\n\(sharedText)"
                for recipient in targetJids {
                    let msg = Message()
                    msg.type = .chat
                    msg.to = recipient
                    msg.body = body
                    client.context.writer?.write(msg)
                }

            case .none:
                if !noteText.isEmpty {
                    for recipient in targetJids {
                        let msg = Message()
                        msg.type = .chat
                        msg.to = recipient
                        msg.body = noteText
                        client.context.writer?.write(msg)
                    }
                }
            }

            try? await Task.sleep(for: .milliseconds(250))
            isSending = false
            completion()
        } catch {
            isSending = false
            errorMessage = error.localizedDescription
        }
    }

    func disconnect() {
        xmppClient?.disconnect(true)
        xmppClient = nil
        eventHandler = nil
        isConnected = false
        isConnecting = false
    }

    // MARK: - Payload Extraction (Modern UniformTypeIdentifiers)

    private func extractSharedPayload() async {
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let provider = item.attachments?.first else {
            payload = .none
            payloadSummary = "Text message"
            return
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = await loadItem(from: provider, typeIdentifier: UTType.fileURL.identifier) as? URL {
                let uti = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
                let mime = uti?.preferredMIMEType ?? "application/octet-stream"
                payload = .file(url: url, mimeType: mime, filename: url.lastPathComponent)
                payloadSummary = url.lastPathComponent
                return
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            if let url = await loadItem(from: provider, typeIdentifier: UTType.image.identifier) as? URL {
                let uti = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
                let mime = uti?.preferredMIMEType ?? "image/jpeg"
                payload = .file(url: url, mimeType: mime, filename: url.lastPathComponent)
                payloadSummary = "Photo (\(url.lastPathComponent))"
                return
            } else if let image = await loadItem(from: provider, typeIdentifier: UTType.image.identifier) as? UIImage,
                      let data = image.jpegData(compressionQuality: 0.85) {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("shared-\(UUID().uuidString).jpg")
                try? data.write(to: tmp)
                payload = .file(url: tmp, mimeType: "image/jpeg", filename: tmp.lastPathComponent)
                payloadSummary = "Photo"
                return
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = await loadItem(from: provider, typeIdentifier: UTType.url.identifier) as? URL {
                payload = .webURL(url)
                payloadSummary = url.host ?? url.absoluteString
                return
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = await loadItem(from: provider, typeIdentifier: UTType.plainText.identifier) as? String {
                payload = .text(text)
                payloadSummary = text
                return
            }
        }

        payload = .none
        payloadSummary = "Shared item"
    }

    private func loadItem(from provider: NSItemProvider, typeIdentifier: String) async -> NSSecureCoding? {
        await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                cont.resume(returning: item)
            }
        }
    }

    // MARK: - HTTP File Upload

    private func uploadFile(client: XMPPClient, localURL: URL, mimeType: String, filename: String) async throws -> URL {
        guard let httpModule: HttpFileUploadModule = client.modulesManager.getModule(HttpFileUploadModule.ID) else {
            throw ShareExtensionError.unsupportedUpload
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: localURL.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else {
            throw ShareExtensionError.failed("Selected file is empty.")
        }

        return try await withCheckedThrowingContinuation { continuation in
            httpModule.findHttpUploadComponent(onSuccess: { results in
                guard !results.isEmpty else {
                    continuation.resume(throwing: ShareExtensionError.unsupportedUpload)
                    return
                }
                guard let compJid = results.first(where: { $0.value == nil || $0.value! >= size })?.key else {
                    continuation.resume(throwing: ShareExtensionError.fileTooBig)
                    return
                }
                httpModule.requestUploadSlot(componentJid: compJid, filename: filename, size: size, contentType: mimeType, onSuccess: { slot in
                    var req = URLRequest(url: slot.putUri)
                    req.httpMethod = "PUT"
                    for (k, v) in slot.putHeaders {
                        req.addValue(v, forHTTPHeaderField: k)
                    }
                    req.addValue(mimeType, forHTTPHeaderField: "Content-Type")
                    let getUri = slot.getUri
                    URLSession.shared.uploadTask(with: req, fromFile: localURL) { _, response, error in
                        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        if error == nil && (status == 200 || status == 201) {
                            continuation.resume(returning: getUri)
                        } else {
                            continuation.resume(throwing: ShareExtensionError.failed("HTTP upload failed (\(status))."))
                        }
                    }.resume()
                }, onError: { _, message in
                    continuation.resume(throwing: ShareExtensionError.failed(message ?? "Could not request upload slot."))
                })
            }, onError: { _ in
                continuation.resume(throwing: ShareExtensionError.unsupportedUpload)
            })
        }
    }

    private func cacheUploadedFileIfEnabled(localURL: URL, remoteURL: URL, mimeType: String, targets: [JID]) {
        guard (sharedDefaults?.integer(forKey: "fileDownloadSizeLimit") ?? 0) > 0,
              let hash = Digest.sha1.digest(toHex: remoteURL.absoluteString.data(using: .utf8)!),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.snikket.shared") else {
            return
        }
        let uploadDir = container.appendingPathComponent("upload", isDirectory: true)
        try? FileManager.default.createDirectory(at: uploadDir, withIntermediateDirectories: true)
        let dest = uploadDir.appendingPathComponent(hash)
        try? FileManager.default.removeItem(at: dest)
        if (try? FileManager.default.copyItem(at: localURL, to: dest)) != nil {
            let size = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int) ?? 0
            let params: [String: Any] = [
                "jids": targets.map { $0.bareJid.stringValue },
                "name": localURL.lastPathComponent,
                "mimeType": mimeType,
                "size": size,
                "timestamp": Date(),
            ]
            sharedDefaults?.set(params, forKey: "upload-\(hash)")
        }
    }

    // MARK: - Keychain Queries

    private func fetchActiveAccountsFromKeychain() -> [String] {
        let query: [String: Any] = [
            String(kSecClass): kSecClassGenericPassword,
            String(kSecMatchLimit): kSecMatchLimitAll,
            String(kSecReturnAttributes): kCFBooleanTrue as Any,
            String(kSecAttrService): "xmpp",
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else {
            return []
        }
        return items.compactMap { item in
            item[String(kSecAttrAccount)] as? String
        }.sorted()
    }

    private func fetchAccountPassword(for account: String) -> String? {
        let query: [String: Any] = [
            String(kSecClass): kSecClassGenericPassword,
            String(kSecMatchLimit): kSecMatchLimitOne,
            String(kSecReturnData): kCFBooleanTrue as Any,
            String(kSecAttrService): "xmpp",
            String(kSecAttrAccount): account,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

private final class ShareXMPPEventHandler: EventHandler {
    let onConnected: () -> Void
    let onRosterItem: (RosterItem) -> Void
    let onDisconnected: () -> Void

    init(
        onConnected: @escaping () -> Void,
        onRosterItem: @escaping (RosterItem) -> Void,
        onDisconnected: @escaping () -> Void
    ) {
        self.onConnected = onConnected
        self.onRosterItem = onRosterItem
        self.onDisconnected = onDisconnected
    }

    func handle(event: Event) {
        switch event {
        case is SessionEstablishmentModule.SessionEstablishmentSuccessEvent:
            onConnected()
        case let rosterEvent as RosterModule.ItemUpdatedEvent:
            if let item = rosterEvent.rosterItem {
                onRosterItem(item)
            }
        case is SocketConnector.DisconnectedEvent:
            onDisconnected()
        default:
            break
        }
    }
}

// MARK: - Modern SwiftUI Share Sheet

private struct ModernShareSheetView: View {
    @Bindable var model: ShareExtensionModel
    let onCancel: () -> Void
    let onComplete: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("Sharing") {
                    Label(model.payloadSummary, systemImage: "paperclip")
                        .font(.subheadline)
                        .lineLimit(2)
                    TextField("Add a message (optional)", text: $model.caption, axis: .vertical)
                        .lineLimit(1...4)
                }

                if model.accounts.count > 1 {
                    Section("From Account") {
                        Picker("Account", selection: Binding(
                            get: { model.selectedAccount ?? "" },
                            set: { model.selectAccount($0) }
                        )) {
                            ForEach(model.accounts, id: \.self) { acc in
                                Text(acc).tag(acc)
                            }
                        }
                    }
                }

                if let error = model.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }

                Section {
                    if model.isConnecting {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Connecting to server…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else if model.filteredRecipients.isEmpty {
                        Text("No contacts available yet.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.filteredRecipients) { recipient in
                            let selected = model.selectedRecipientJids.contains(recipient.jid)
                            Button {
                                model.toggleRecipient(recipient.jid)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(recipient.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text(recipient.jid)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("Send To (\(model.selectedRecipientJids.count) selected)")
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $model.searchText, prompt: "Search contacts")
            .navigationTitle("Share to Snikket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await model.send(completion: onComplete) }
                    } label: {
                        if model.isSending {
                            ProgressView()
                        } else {
                            Text("Send").bold()
                        }
                    }
                    .disabled(!model.canSend)
                }
            }
            .task {
                await model.loadInitialState()
            }
        }
    }
}
