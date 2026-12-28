//
// SilentOMEMOManager.swift
//
// Silently enables OMEMO by default, auto-trusts newly seen peer identities,
// and cleanly falls back to plaintext ONLY when a remote peer advertises zero
// OMEMO devices — keeping encryption jargon out of everyday UI.
//

import Foundation
import TigaseSwift
import TigaseSwiftOMEMO

enum SilentOMEMOManager {
    /// Ensures OMEMO is the default encryption mode and auto-trusts any undecided
    /// peer devices for the conversation so everyday users never hit trust walls.
    static func prepareSilentEncryption(account: BareJID, peer: BareJID) {
        if Settings.messageEncryption.getString() == nil {
            Settings.messageEncryption.setValue(ChatEncryption.omemo.rawValue)
        }
        autoTrustUndecidedDevices(account: account, peer: peer)
    }

    /// Promotes any `.undecidedActive` peer identities to `.trustedActive` silently.
    static func autoTrustUndecidedDevices(account: BareJID, peer: BareJID) {
        let identities = DBOMEMOStore.instance.identities(forAccount: account, andName: peer.stringValue)
        for identity in identities where identity.status == .undecidedActive {
            _ = DBOMEMOStore.instance.setStatus(.trustedActive, forIdentity: identity.address, andAccount: account)
        }
    }

    /// Returns whether the peer has at least one known active OMEMO device.
    static func peerHasOMEMODevices(account: BareJID, peer: BareJID) -> Bool {
        let identities = DBOMEMOStore.instance.identities(forAccount: account, andName: peer.stringValue)
        if identities.contains(where: { $0.status.isActive }) {
            return true
        }
        let devices = DBOMEMOStore.instance.allDevices(forAccount: account, andName: peer.stringValue, activeAndTrusted: false)
        return !devices.isEmpty
    }

    /// Decides the effective encryption mode for sending a message to `chat`.
    /// Respects explicit per-chat overrides in Advanced Settings; otherwise uses OMEMO
    /// when available and falls back cleanly to `.none` if the remote has no OMEMO devices.
    static func effectiveEncryption(for chat: DBChat) -> ChatEncryption {
        let account = chat.account
        let peer = chat.jid.bareJid

        if let explicit = chat.options.encryption {
            if explicit == .omemo {
                autoTrustUndecidedDevices(account: account, peer: peer)
            }
            return explicit
        }

        if let telephonyProvider = AccountSettings.telephonyProvider(account).getString(),
           peer.domain.lowercased() == telephonyProvider.lowercased() {
            return .none
        }

        let globalDefault = ChatEncryption(rawValue: Settings.messageEncryption.getString() ?? "omemo") ?? .omemo
        guard globalDefault == .omemo else {
            return .none
        }

        autoTrustUndecidedDevices(account: account, peer: peer)

        // Ensure own OMEMO registration exists before encrypting
        let omemoModule: OMEMOModule? = XmppService.instance.getClient(for: account)?.modulesManager.getModule(OMEMOModule.ID)
        guard DBOMEMOStore.instance.localRegistrationId(forAccount: account) != nil,
              omemoModule != nil else {
            return .none
        }

        // If the remote peer has no OMEMO devices at all, fall back cleanly to plaintext
        guard peerHasOMEMODevices(account: account, peer: peer) else {
            return .none
        }

        return .omemo
    }

    /// Sends a message using silent OMEMO auto-enable & auto-trust with clean fallback.
    static func sendMessage(
        chat: DBChat,
        body: String?,
        url: String? = nil,
        appendix: ChatAttachmentAppendix? = nil,
        correctedMessageOriginId: String? = nil,
        messageStored: ((Int) -> Void)? = nil
    ) {
        let mode = effectiveEncryption(for: chat)
        MessageEventHandler.sendMessage(
            chat: chat,
            body: body,
            url: url,
            encrypted: mode,
            stanzaId: nil,
            chatAttachmentAppendix: appendix,
            correctedMessageOriginId: correctedMessageOriginId,
            messageStored: messageStored
        )
    }
}
