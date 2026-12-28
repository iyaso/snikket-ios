//
// AvatarBadgeView.swift
//
// Modern circular avatar with deterministic gradient initials,
// optional group glyph, and subtle presence status indicator.
//

import SwiftUI
import UIKit

enum PresenceStatus: String, Hashable, Sendable {
    case online
    case chat
    case away
    case extendedAway
    case busy
    case offline

    var color: Color {
        switch self {
        case .online, .chat: return SnikketTheme.onlineGreen
        case .away, .extendedAway: return SnikketTheme.awayAmber
        case .busy: return SnikketTheme.busyRed
        case .offline: return SnikketTheme.offlineGray
        }
    }

    var label: String {
        switch self {
        case .online: return "Online"
        case .chat: return "Available"
        case .away: return "Away"
        case .extendedAway: return "Extended Away"
        case .busy: return "Do Not Disturb"
        case .offline: return "Offline"
        }
    }

    var showsDot: Bool {
        self != .offline
    }
}

struct AvatarBadgeView: View {
    let displayName: String
    let seed: String
    let image: UIImage?
    let isGroup: Bool
    let presence: PresenceStatus
    let size: CGFloat

    init(
        displayName: String,
        seed: String,
        image: UIImage? = nil,
        isGroup: Bool = false,
        presence: PresenceStatus = .offline,
        size: CGFloat = 48
    ) {
        self.displayName = displayName
        self.seed = seed
        self.image = image
        self.isGroup = isGroup
        self.presence = presence
        self.size = size
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            avatarCircle
                .frame(width: size, height: size)
                .clipShape(Circle())

            if !isGroup && presence.showsDot {
                let dotSize = max(10, size * 0.25)
                Circle()
                    .fill(presence.color)
                    .frame(width: dotSize, height: dotSize)
                    .overlay(
                        Circle()
                            .strokeBorder(SnikketTheme.surfacePrimary, lineWidth: max(1.5, dotSize * 0.18))
                    )
                    .offset(x: 1, y: 1)
                    .accessibilityLabel(presence.label)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isGroup ? "Group \(displayName)" : "\(displayName), \(presence.label)")
    }

    @ViewBuilder
    private var avatarCircle: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                SnikketTheme.gradient(for: seed)
                if isGroup {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: size * 0.40, weight: .semibold))
                        .foregroundStyle(.white)
                } else {
                    Text(SnikketTheme.initials(for: displayName))
                        .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
        }
    }
}
