//
// InviteFriendSheetView.swift
//
// Modern Invite a Friend QR & Share sheet.
// Carries the logged-in user's server + invite URI (attempting XEP-0401 ad-hoc
// server invite generation when online, with clean contact+server xmpp: QR fallback).
//

import CoreImage.CIFilterBuiltins
import os
import SwiftUI
import TigaseSwift
import UIKit

enum InviteQRMode: String, CaseIterable, Identifiable {
    case inviteToServer = "Invite to Server"
    case myContact = "My Contact"

    var id: String { rawValue }
}

struct InviteFriendSheetView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var mode: InviteQRMode = .inviteToServer
    @State private var serverInviteURL: String?
    @State private var serverInviteXmppURI: String?
    @State private var isGeneratingInvite = false
    @State private var copiedFeedback = false
    @State private var renderedQRImage: UIImage?

    private nonisolated static let ciContext = CIContext()

    private var account: AccountSnapshot? {
        store.primaryAccount
    }

    /// Always carries the logged-in user's server + invite URI (with contact-QR fallback)
    private var qrPayload: String {
        guard let account else { return "" }
        switch mode {
        case .inviteToServer:
            if let xmpp = serverInviteXmppURI, !xmpp.isEmpty {
                return xmpp
            }
            if let landing = serverInviteURL, !landing.isEmpty {
                return landing
            }
            // Fallback: roster+ibr URI carrying BOTH inviter JID and logged-in user's server
            return InviteLinkBuilder.contactInviteURI(jid: account.jid, displayName: account.displayName, includeIBR: true)
        case .myContact:
            return InviteLinkBuilder.contactInviteURI(jid: account.jid, displayName: account.displayName, includeIBR: false)
        }
    }

    private var shareMessage: String {
        guard let account else { return "" }
        let link = serverInviteURL ?? qrPayload
        return InviteLinkBuilder.shareMessage(
            displayName: account.displayName,
            serverDomain: account.domain,
            inviteLink: link
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: SnikketTheme.Spacing.lg) {
                    Picker("QR Mode", selection: $mode) {
                        ForEach(InviteQRMode.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, SnikketTheme.Spacing.md)

                    VStack(spacing: SnikketTheme.Spacing.md) {
                        if let account {
                            HStack(spacing: 12) {
                                AvatarBadgeView(
                                    displayName: account.displayName,
                                    seed: account.jid,
                                    image: store.avatarImage(account: account.jid, jid: account.jid),
                                    presence: account.connection == .connected ? .online : .offline,
                                    size: 46
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.displayName)
                                        .font(.headline)
                                    Text(account.jid)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }

                        if let qrImage = renderedQRImage {
                            Image(uiImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 224, height: 224)
                                .padding(18)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                        } else {
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .fill(SnikketTheme.surfaceTertiary)
                                .frame(width: 240, height: 240)
                                .overlay { ProgressView() }
                        }

                        VStack(spacing: 4) {
                            if isGeneratingInvite {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Requesting server invite link…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else if let account {
                                Text(mode == .inviteToServer
                                     ? "Friends can scan this QR code to join \(account.domain) and connect with you."
                                     : "Scan this code from any Snikket or XMPP app to add \(account.displayName).")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                        }
                    }
                    .padding(SnikketTheme.Spacing.lg)
                    .snikketGlassSurface(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .padding(.horizontal, SnikketTheme.Spacing.md)

                    VStack(spacing: SnikketTheme.Spacing.sm) {
                        ShareLink(item: shareMessage) {
                            Label("Share Invite", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .snikketPrimaryButtonStyle()
                        .disabled(qrPayload.isEmpty)

                        Button {
                            UIPasteboard.general.string = serverInviteURL ?? qrPayload
                            withAnimation(.snappy) { copiedFeedback = true }
                            Task {
                                try? await Task.sleep(for: .seconds(1.8))
                                withAnimation(.smooth) { copiedFeedback = false }
                            }
                        } label: {
                            Label(copiedFeedback ? "Copied!" : "Copy Invite Link", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .snikketSecondaryButtonStyle()
                        .disabled(qrPayload.isEmpty)
                    }
                    .padding(.horizontal, SnikketTheme.Spacing.lg)
                }
                .padding(.vertical, SnikketTheme.Spacing.md)
            }
            .background(SnikketTheme.surfaceGrouped.ignoresSafeArea())
            .navigationTitle("Invite a Friend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: qrPayload) {
                let payload = qrPayload
                renderedQRImage = await Task.detached(priority: .userInitiated) {
                    Self.generateQRImage(from: payload)
                }.value
            }
            .task {
                await requestServerInviteIfConnected()
            }
        }
    }

    private func requestServerInviteIfConnected() async {
        guard let accountStr = account?.jid else { return }
        let accountJid = BareJID(accountStr)
        guard let client = XmppService.instance.getClient(for: accountJid),
              client.state == .connected,
              let writer = client.context.writer else {
            return
        }

        isGeneratingInvite = true
        defer { isGeneratingInvite = false }

        // XEP-0401 Ad-Hoc Invite Command: urn:xmpp:invite#invite
        let iq = Iq()
        iq.type = .set
        iq.to = JID(accountJid.domain)
        let cmd = Element(name: "command", xmlns: "http://jabber.org/protocol/commands")
        cmd.setAttribute("node", value: "urn:xmpp:invite#invite")
        cmd.setAttribute("action", value: "execute")
        iq.addChild(cmd)

        let result: (String?, String?) = await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            writer.write(iq, timeout: 8, callback: { response in
                let shouldResume = resumed.withLock { already in
                    if already { return false }
                    already = true
                    return true
                }
                guard shouldResume else { return }
                guard let response, (response.type ?? .error) != .error else {
                    continuation.resume(returning: (nil, nil))
                    return
                }
                let commandEl = response.findChild(name: "command", xmlns: "http://jabber.org/protocol/commands")
                let formEl = commandEl?.findChild(name: "x", xmlns: "jabber:x:data")
                let fields = formEl?.getChildren().filter { $0.name == "field" } ?? []
                var landing: String?
                var uri: String?
                for field in fields {
                    let varName = field.getAttribute("var")
                    let val = field.findChild(name: "value")?.value
                    if varName == "landing-url" { landing = val }
                    if varName == "uri" { uri = val }
                }
                continuation.resume(returning: (landing, uri))
            })
        }

        if let landing = result.0, !landing.isEmpty {
            serverInviteURL = landing
        }
        if let uri = result.1, !uri.isEmpty {
            serverInviteXmppURI = uri
        }
    }

    private nonisolated static func generateQRImage(from string: String) -> UIImage? {
        guard !string.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = Self.ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

enum InviteLinkBuilder {
    static func contactInviteURI(jid: String, displayName: String?, includeIBR: Bool) -> String {
        var params: [String] = []
        if includeIBR {
            params.append("ibr=y")
        }
        if let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty,
           let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            params.append("name=\(encoded)")
        }
        let suffix = params.isEmpty ? "" : ";" + params.joined(separator: ";")
        return "xmpp:\(jid)?roster\(suffix)"
    }

    static func shareMessage(displayName: String, serverDomain: String, inviteLink: String) -> String {
        "Join me on Snikket (\(serverDomain))! Tap or paste this invite link in Snikket to chat with \(displayName): \(inviteLink)"
    }
}
