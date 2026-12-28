//
// ChatCall.swift
//
// Snikket iOS
//

import Foundation
import TigaseSwift

public struct ChatCallAppendix: AppendixProtocol, Codable, Hashable, Sendable {
    public enum Outcome: String, Codable, Hashable, Sendable {
        case completed
        case missed
        case declined
        case cancelled
        case answeredElsewhere
    }

    public var isVideo: Bool
    public var successful: Bool
    public var durationSeconds: Int
    public var outcome: Outcome

    public init(isVideo: Bool, successful: Bool, durationSeconds: Int = 0, outcome: Outcome) {
        self.isVideo = isVideo
        self.successful = successful
        self.durationSeconds = durationSeconds
        self.outcome = outcome
    }

    public static func formatDuration(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        if mins >= 60 {
            let hrs = mins / 60
            return String(format: "%d:%02d:%02d", hrs, mins % 60, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    public func summaryText(isOutgoing: Bool) -> String {
        let kind = isVideo ? "Video call" : "Voice call"
        switch outcome {
        case .completed:
            if durationSeconds > 0 {
                return "\(kind) · \(Self.formatDuration(durationSeconds))"
            }
            return isOutgoing ? "Outgoing \(kind.lowercased())" : "Incoming \(kind.lowercased())"
        case .missed:
            return isOutgoing ? "No answer" : "Missed \(kind.lowercased())"
        case .declined:
            return isOutgoing ? "Declined" : "Declined \(kind.lowercased())"
        case .cancelled:
            return isOutgoing ? "Cancelled \(kind.lowercased())" : "Missed \(kind.lowercased())"
        case .answeredElsewhere:
            return "Answered on another device"
        }
    }
}

class ChatCall: ChatEntry {
    let summary: String
    let appendix: ChatCallAppendix

    init(
        id: Int,
        timestamp: Date,
        account: BareJID,
        jid: BareJID,
        state: MessageState,
        summary: String,
        appendix: ChatCallAppendix,
        authorNickname: String? = nil,
        authorJid: BareJID? = nil,
        recipientNickname: String? = nil,
        participantId: String? = nil,
        encryption: MessageEncryption = .none,
        encryptionFingerprint: String? = nil,
        error: String? = nil
    ) {
        self.summary = summary
        self.appendix = appendix
        super.init(
            id: id,
            timestamp: timestamp,
            account: account,
            jid: jid,
            state: state,
            authorNickname: authorNickname,
            authorJid: authorJid,
            recipientNickname: recipientNickname,
            participantId: participantId,
            encryption: encryption,
            encryptionFingerprint: encryptionFingerprint,
            error: error
        )
    }

    override func copyText(withTimestamp: Bool, withSender: Bool) -> String? {
        if let prefix = super.copyText(withTimestamp: withTimestamp, withSender: withSender) {
            return "\(prefix) \(summary)"
        }
        return summary
    }

    override func isMergeable() -> Bool {
        return false
    }
}
