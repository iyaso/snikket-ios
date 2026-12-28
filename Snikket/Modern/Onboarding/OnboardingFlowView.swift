//
// OnboardingFlowView.swift
//
// Modern Apple-native Welcome -> Server Picker -> Create Account / Sign In flow.
// ZERO hardcoded default server domains.
// Uses native Keychain Strong Password AutoFill (.newPassword) — no password generator toggle.
// Surfaces exact XMPP server registration errors before friendly fallbacks.
// Automatically adds the inviter contact/chat upon invite-based sign-up.
//

import SwiftUI
import TigaseSwift
import UIKit

struct OnboardingFlowView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var bindableRouter = router
        NavigationStack(path: $bindableRouter.onboardingPath) {
            WelcomeStepView()
                .navigationDestination(for: OnboardingStep.self) { step in
                    switch step {
                    case .serverPicker:
                        ServerPickerView()
                    case .createAccount(let domain, let preauth, let inviterJid, let suggestedUsername):
                        CreateAccountView(
                            domain: domain,
                            preauth: preauth,
                            inviterJid: inviterJid,
                            suggestedUsername: suggestedUsername
                        )
                    case .signIn(let prefilledHandle, let serverDomain):
                        SignInView(prefilledHandle: prefilledHandle, serverDomain: serverDomain)
                    }
                }
        }
    }
}

// MARK: - Step 1: Welcome

private struct WelcomeStepView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing: SnikketTheme.Spacing.xl) {
                VStack(spacing: SnikketTheme.Spacing.md) {
                    Image("appLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .shadow(color: SnikketTheme.accent.opacity(0.22), radius: 18, y: 8)
                        .padding(.top, 28)

                    VStack(spacing: SnikketTheme.Spacing.xs) {
                        Text("Welcome to Snikket")
                            .font(.largeTitle.bold())
                            .multilineTextAlignment(.center)
                        Text("Private messaging, voice, and video calls on your own server.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                }

                VStack(alignment: .leading, spacing: 14) {
                    featureRow(
                        icon: "lock.shield.fill",
                        tint: SnikketTheme.accent,
                        title: "Private by Default",
                        subtitle: "End-to-end encryption works automatically behind the scenes."
                    )
                    featureRow(
                        icon: "video.fill",
                        tint: SnikketTheme.onlineGreen,
                        title: "Crisp Calls & Media",
                        subtitle: "Share photos, voice notes, locations, and HD voice or video calls."
                    )
                    featureRow(
                        icon: "qrcode",
                        tint: .indigo,
                        title: "Join with an Invite or Server",
                        subtitle: "Scan a QR code, paste an invite link, or enter your community server."
                    )
                }
                .padding(SnikketTheme.Spacing.md)
                .snikketGlassSurface(in: RoundedRectangle(cornerRadius: SnikketTheme.Radius.card, style: .continuous))

                VStack(spacing: SnikketTheme.Spacing.sm) {
                    Button {
                        router.pushOnboarding(.serverPicker)
                    } label: {
                        Text("Get Started")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .snikketPrimaryButtonStyle()
                    .accessibilityIdentifier("welcome.getStarted")

                    HStack(spacing: SnikketTheme.Spacing.sm) {
                        Button {
                            router.presentSheet(.qrScanner(.onboardingInvite))
                        } label: {
                            Label("Scan QR", systemImage: "qrcode.viewfinder")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .snikketSecondaryButtonStyle()

                        Button {
                            router.pushOnboarding(.signIn(prefilledHandle: nil, serverDomain: nil))
                        } label: {
                            Label("Sign In", systemImage: "person.crop.circle")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .snikketSecondaryButtonStyle()
                        .accessibilityIdentifier("welcome.signIn")
                    }

                    Button {
                        if let url = URL(string: "https://snikket.org/app/learn?ref=app") {
                            openURL(url)
                        }
                    } label: {
                        Text("What is Snikket?")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, SnikketTheme.Spacing.lg)
            .padding(.bottom, SnikketTheme.Spacing.xl)
        }
        .background(SnikketTheme.surfaceGrouped.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }

    private func featureRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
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

// MARK: - Step 2: Server & Invite Picker (ZERO hardcoded domains)

struct ServerPickerView: View {
    @Environment(AppRouter.self) private var router

    @State private var inputText = ""
    @State private var isResolving = false
    @State private var errorMessage: String?
    @FocusState private var isFieldFocused: Bool

    private var parsedPreview: ParsedInvite? {
        InviteParser.parse(inputText)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SnikketTheme.Spacing.lg) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Choose Your Server")
                        .font(.title2.bold())
                    Text("Enter your server domain, full handle, or paste an invite link or share message.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "globe")
                            .foregroundStyle(.secondary)
                        TextField("Server domain, handle, or invite link", text: $inputText, axis: .vertical)
                            .lineLimit(1...4)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .focused($isFieldFocused)
                            .submitLabel(.continue)
                            .onSubmit {
                                Task { await continueTapped() }
                            }
                            .accessibilityIdentifier("serverPicker.input")

                        if !inputText.isEmpty {
                            Button {
                                inputText = ""
                                errorMessage = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityLabel("Clear input")
                        }
                    }
                    .padding(14)
                    .background(SnikketTheme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if let parsedPreview {
                        detectionChip(for: parsedPreview)
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            inputText = pasted
                            errorMessage = nil
                        }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .snikketSecondaryButtonStyle()

                    Button {
                        router.presentSheet(.qrScanner(.onboardingInvite))
                    } label: {
                        Label("Scan QR", systemImage: "qrcode.viewfinder")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .snikketSecondaryButtonStyle()
                }

                Button {
                    Task { await continueTapped() }
                } label: {
                    HStack {
                        if isResolving {
                            ProgressView()
                                .tint(.white)
                        }
                        Text(continueButtonTitle)
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .snikketPrimaryButtonStyle()
                .disabled(isResolving || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("serverPicker.continue")

                if case .serverDomain(let domain) = parsedPreview {
                    Button {
                        router.pushOnboarding(.signIn(prefilledHandle: nil, serverDomain: domain))
                    } label: {
                        Text("Already have an account on \(domain)? Sign In")
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .foregroundStyle(SnikketTheme.accent)
                }
            }
            .padding(SnikketTheme.Spacing.lg)
        }
        .background(SnikketTheme.surfaceGrouped.ignoresSafeArea())
        .navigationTitle("Get Started")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            isFieldFocused = true
        }
    }

    private var continueButtonTitle: String {
        switch parsedPreview {
        case .accountHandle:
            return "Continue to Sign In"
        case .webInviteURL:
            return isResolving ? "Resolving Invite…" : "Open Invite"
        case .xmppURI(_, _, _, let action, _, let ibr, _, _):
            return (action == .register || ibr) ? "Create Account" : "Continue"
        default:
            return "Continue"
        }
    }

    @ViewBuilder
    private func detectionChip(for invite: ParsedInvite) -> some View {
        let (icon, text): (String, String) = {
            switch invite {
            case .serverDomain(let domain):
                return ("server.rack", "Server: \(domain)")
            case .accountHandle(let local, let domain):
                return ("person.crop.circle.fill", "Existing account: \(local)@\(domain)")
            case .xmppURI(let jid, _, let domain, let action, let preauth, let ibr, _, _):
                if action == .register || ibr || preauth != nil {
                    return ("envelope.badge.shield.half.filled", "Invite for \(domain)")
                }
                return ("person.fill", "XMPP address: \(jid)")
            case .webInviteURL(let url):
                return ("link.circle.fill", "Web invite link on \(url.host ?? url.absoluteString)")
            }
        }()

        Label(text, systemImage: icon)
            .font(.footnote.weight(.medium))
            .foregroundStyle(SnikketTheme.accent)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(SnikketTheme.accent.opacity(0.12), in: Capsule())
    }

    private func continueTapped() async {
        errorMessage = nil
        guard let parsed = InviteParser.parse(inputText) else {
            errorMessage = InviteResolutionError.invalidFormat.localizedDescription
            return
        }

        switch parsed {
        case .webInviteURL(let url):
            isResolving = true
            defer { isResolving = false }
            do {
                let resolved = try await InviteParser.resolveWebInvite(url)
                router.route(parsedInvite: resolved, isSignedIn: false)
            } catch {
                errorMessage = error.localizedDescription
            }
        default:
            router.route(parsedInvite: parsed, isSignedIn: false)
        }
    }
}

// MARK: - Step 3A: Create Account

struct CreateAccountView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router

    let domain: String
    let preauth: String?
    let inviterJid: String?
    let suggestedUsername: String?

    @State private var username: String
    @State private var password = ""
    @State private var showPassword = false
    @State private var email = ""
    @State private var requiresEmail = false
    @State private var instructions: String?
    @State private var isLoadingForm = true
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var registrationController = XMPPRegistrationController()

    @State private var certPrompt: CertificatePromptContext?

    init(domain: String, preauth: String?, inviterJid: String?, suggestedUsername: String?) {
        self.domain = domain
        self.preauth = preauth
        self.inviterJid = inviterJid
        self.suggestedUsername = suggestedUsername
        _username = State(initialValue: suggestedUsername ?? "")
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "server.rack")
                        .font(.title3)
                        .foregroundStyle(SnikketTheme.accent)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(domain)
                            .font(.headline)
                        Text(preauth != nil ? "Invite code applied" : "New account registration")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                if let inviterJid {
                    Label("You'll automatically connect with \(inviterJid)", systemImage: "person.badge.plus")
                        .font(.footnote)
                        .foregroundStyle(SnikketTheme.onlineGreen)
                }
            }

            Section {
                HStack {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("createAccount.username")
                    Text("@\(domain)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Group {
                        if showPassword {
                            TextField("Password", text: $password)
                        } else {
                            SecureField("Password", text: $password)
                        }
                    }
                    .textContentType(.newPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("createAccount.password")

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                }

                if requiresEmail {
                    TextField("Email address", text: $email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } header: {
                Text("Account Details")
            } footer: {
                if let instructions, !instructions.isEmpty {
                    Text(instructions)
                } else {
                    Text("iOS Keychain can suggest and securely save a strong password for you.")
                }
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button {
                    Task { await register() }
                } label: {
                    HStack {
                        Spacer()
                        if isSubmitting {
                            ProgressView()
                                .padding(.trailing, 6)
                        }
                        Text(isSubmitting ? "Creating Account…" : "Create Account")
                            .font(.headline)
                        Spacer()
                    }
                }
                .disabled(isSubmitting || trimmedUsername.isEmpty || password.isEmpty)
                .accessibilityIdentifier("createAccount.submit")
            }
        }
        .navigationTitle("Create Account")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .top) {
            if isLoadingForm {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Checking \(domain)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .snikketGlassSurface(in: Capsule())
                .padding(.top, 8)
            }
        }
        .task {
            await loadRegistrationForm()
        }
        .onDisappear {
            registrationController.cancel()
        }
        .alert(item: $certPrompt) { prompt in
            Alert(
                title: Text("Verify Server Certificate"),
                message: Text("Server \(domain) presented a certificate for \(prompt.certInfo.details.name) (SHA-1: \(prompt.certInfo.details.fingerprintSha1)). Do you trust this certificate?"),
                primaryButton: .default(Text("Trust")) { prompt.decision(true) },
                secondaryButton: .cancel(Text("Cancel")) { prompt.decision(false) }
            )
        }
    }

    private var trimmedUsername: String {
        let raw = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if let at = raw.firstIndex(of: "@") {
            return String(raw[..<at])
        }
        return raw
    }

    private func loadRegistrationForm() async {
        isLoadingForm = true
        defer { isLoadingForm = false }
        do {
            let snapshot = try await registrationController.fetchForm(
                domain: domain,
                preauth: preauth,
                suggestedUsername: suggestedUsername,
                onCertificateError: { certInfo, decision in
                    certPrompt = CertificatePromptContext(certInfo: certInfo, decision: decision)
                }
            )
            instructions = snapshot.instructions
            requiresEmail = snapshot.requiresEmail
            if username.isEmpty, !snapshot.initialUsername.isEmpty {
                username = snapshot.initialUsername
            }
        } catch {
            // Surface exact server registration error immediately if server rejects IBR
            errorMessage = error.localizedDescription
        }
    }

    private func register() async {
        errorMessage = nil
        let cleanUser = trimmedUsername
        guard !cleanUser.isEmpty, !password.isEmpty else { return }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let acceptedCert = try await registrationController.submit(
                domain: domain,
                username: cleanUser,
                password: password,
                email: requiresEmail ? email.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
                preauth: preauth,
                onCertificateError: { certInfo, decision in
                    certPrompt = CertificatePromptContext(certInfo: certInfo, decision: decision)
                }
            )

            let bareJid = BareJID(localPart: cleanUser, domain: domain)
            let account = AccountManager.getAccount(for: bareJid) ?? AccountManager.Account(name: bareJid)
            account.active = true
            account.acceptCertificate(acceptedCert)
            AccountManager.save(account: account)
            AccountManager.resetAccountSettingsToDefaults(account: bareJid)
            account.password = password

            store.refreshAll()
            router.onboardingPath.removeAll()

            // Automatically add the inviter contact & open chat when signed up from an invite
            if let inviterJid {
                store.handlePostSignUpInviter(account: bareJid.stringValue, inviterJid: inviterJid, preauth: preauth)
            }
            router.pendingInvite = nil
            store.maybePresentFirstOpenPermissionsSheet()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Step 3B: Sign In

struct SignInView: View {
    @Environment(SnikketStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    let isModalAddAccount: Bool

    @State private var handle: String
    @State private var password = ""
    @State private var showPassword = false
    @State private var isSigningIn = false
    @State private var errorMessage: String?
    @State private var certPrompt: CertificatePromptContext?
    @State private var validator = XMPPSignInValidator()

    init(prefilledHandle: String? = nil, serverDomain: String? = nil, isModalAddAccount: Bool = false) {
        self.isModalAddAccount = isModalAddAccount
        if let prefilledHandle, !prefilledHandle.isEmpty {
            _handle = State(initialValue: prefilledHandle)
        } else if let serverDomain, !serverDomain.isEmpty {
            _handle = State(initialValue: "@\(serverDomain)")
        } else {
            _handle = State(initialValue: "")
        }
    }

    var body: some View {
        Form {
            Section {
                TextField("Address (name@server.tld)", text: $handle)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("signIn.handle")

                HStack {
                    Group {
                        if showPassword {
                            TextField("Password", text: $password)
                        } else {
                            SecureField("Password", text: $password)
                        }
                    }
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("signIn.password")

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                }
            } header: {
                Text("Account Credentials")
            } footer: {
                Text("Enter the full address provided by your Snikket or XMPP server.")
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button {
                    Task { await signIn() }
                } label: {
                    HStack {
                        Spacer()
                        if isSigningIn {
                            ProgressView()
                                .padding(.trailing, 6)
                        }
                        Text(isSigningIn ? "Signing In…" : "Sign In")
                            .font(.headline)
                        Spacer()
                    }
                }
                .disabled(isSigningIn || parsedJID == nil || password.isEmpty)
                .accessibilityIdentifier("signIn.submit")
            }
        }
        .navigationTitle(isModalAddAccount ? "Add Account" : "Sign In")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            validator.cleanup()
        }
        .alert(item: $certPrompt) { prompt in
            Alert(
                title: Text("Verify Server Certificate"),
                message: Text("Server presented a certificate for \(prompt.certInfo.details.name) (SHA-1: \(prompt.certInfo.details.fingerprintSha1)). Do you trust this certificate?"),
                primaryButton: .default(Text("Trust")) { prompt.decision(true) },
                secondaryButton: .cancel(Text("Cancel")) { prompt.decision(false) }
            )
        }
    }

    private var parsedJID: BareJID? {
        guard case .accountHandle(let local, let domain) = InviteParser.parse(handle) else {
            return nil
        }
        return BareJID(localPart: local, domain: domain)
    }

    private func signIn() async {
        errorMessage = nil
        guard let jid = parsedJID else {
            errorMessage = OnboardingAuthError.invalidHandle.localizedDescription
            return
        }

        isSigningIn = true
        defer { isSigningIn = false }

        do {
            let acceptedCert = try await validator.validate(
                jid: jid,
                password: password,
                onCertificateError: { certInfo, decision in
                    certPrompt = CertificatePromptContext(certInfo: certInfo, decision: decision)
                }
            )

            let account = AccountManager.getAccount(for: jid) ?? AccountManager.Account(name: jid)
            account.active = true
            account.acceptCertificate(acceptedCert)
            AccountManager.save(account: account)
            AccountManager.resetAccountSettingsToDefaults(account: jid)
            account.password = password

            store.refreshAll()
            if isModalAddAccount {
                dismiss()
            } else {
                router.onboardingPath.removeAll()
                store.maybePresentFirstOpenPermissionsSheet()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Certificate Prompt Wrapper

struct CertificatePromptContext: Identifiable {
    let id = UUID()
    let certInfo: SslCertificateInfo
    let decision: (Bool) -> Void
}
