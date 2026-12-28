//
// PermissionsSheetView.swift
//
// Sleek, dismissible first-open notifications prompt shown AFTER sign-in.
// Satisfies App Store Guideline 5.1.1: never blocks app usage and requests
// Camera/Mic/Photos/Location strictly just-in-time.
//

import SwiftUI

struct PermissionsSheetView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var isRequesting = false

    var body: some View {
        NavigationStack {
            VStack(spacing: SnikketTheme.Spacing.lg) {
                Spacer(minLength: 12)

                ZStack {
                    Circle()
                        .fill(SnikketTheme.accent.opacity(0.14))
                        .frame(width: 96, height: 96)
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundStyle(SnikketTheme.accent)
                        .symbolRenderingMode(.hierarchical)
                }

                VStack(spacing: SnikketTheme.Spacing.xs) {
                    Text("Stay in the Loop")
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                    Text("Turn on notifications so new messages and incoming calls reach you right away.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, SnikketTheme.Spacing.lg)
                }

                VStack(alignment: .leading, spacing: SnikketTheme.Spacing.sm) {
                    permissionBenefitRow(
                        icon: "message.badge.filled.fill",
                        tint: SnikketTheme.accent,
                        title: "Instant Messages",
                        subtitle: "Know as soon as someone writes to you or mentions you in a group."
                    )
                    permissionBenefitRow(
                        icon: "phone.fill",
                        tint: SnikketTheme.onlineGreen,
                        title: "Voice & Video Calls",
                        subtitle: "Receive calls seamlessly even when Snikket is in the background."
                    )
                    permissionBenefitRow(
                        icon: "hand.raised.fill",
                        tint: .indigo,
                        title: "Only What You Need",
                        subtitle: "Camera, microphone, photos, and location are only asked when you use them."
                    )
                }
                .padding(SnikketTheme.Spacing.md)
                .snikketGlassSurface(in: RoundedRectangle(cornerRadius: SnikketTheme.Radius.card, style: .continuous))
                .padding(.horizontal, SnikketTheme.Spacing.md)

                Spacer()

                VStack(spacing: SnikketTheme.Spacing.sm) {
                    Button {
                        Task {
                            isRequesting = true
                            _ = await store.requestNotificationPermission()
                            isRequesting = false
                            dismiss()
                        }
                    } label: {
                        HStack {
                            if isRequesting {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text("Enable Notifications")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .snikketPrimaryButtonStyle()
                    .disabled(isRequesting)

                    Button {
                        dismiss()
                    } label: {
                        Text("Not Now")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .snikketSecondaryButtonStyle()
                }
                .padding(.horizontal, SnikketTheme.Spacing.lg)
                .padding(.bottom, SnikketTheme.Spacing.lg)
            }
            .background(SnikketTheme.surfaceGrouped.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func permissionBenefitRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}
