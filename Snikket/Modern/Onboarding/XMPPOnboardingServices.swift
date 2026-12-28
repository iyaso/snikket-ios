//
// XMPPOnboardingServices.swift
//
// Async Swift concurrency wrappers around TigaseSwift's InBandRegistrationModule
// and SASL authentication validation, surfacing exact XMPP server error messages
// before falling back to friendly descriptions.
//

import Foundation
import Shared
import TigaseSwift

enum OnboardingAuthError: LocalizedError, Equatable, Sendable {
    case invalidHandle
    case serverError(exactMessage: String)
    case friendly(String)
    case certificateUntrusted(domain: String, name: String, sha1: String, issuer: String?)

    var errorDescription: String? {
        switch self {
        case .invalidHandle:
            return "Please enter a valid account address (for example, name@domain.tld)."
        case .serverError(let exactMessage):
            return exactMessage
        case .friendly(let message):
            return message
        case .certificateUntrusted(let domain, _, _, _):
            return "The security certificate for \(domain) could not be verified automatically."
        }
    }

    /// Surfaces exact XMPP server error text before falling back to friendly condition text.
    static func fromRegistrationFailure(condition: ErrorCondition?, serverText: String?) -> OnboardingAuthError {
        if let raw = serverText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           raw.caseInsensitiveCompare("Unsuccessful registration attempt") != .orderedSame {
            return .serverError(exactMessage: raw)
        }
        guard let condition else {
            return .friendly("The server did not respond to the registration request. Check the server address and try again.")
        }
        switch condition {
        case .conflict:
            return .friendly("That username is already taken on this server.")
        case .feature_not_implemented, .service_unavailable:
            return .friendly("This server requires an invite link or does not allow new registrations.")
        case .not_acceptable, .not_allowed, .forbidden:
            return .friendly("The server rejected those registration details. Check your invite or try a different username.")
        case .not_authorized:
            return .friendly("Your invite token is invalid or has already been used.")
        case .resource_constraint:
            return .friendly("Too many registration attempts. Please wait a moment and try again.")
        default:
            return .friendly("Registration failed (\(condition.rawValue)).")
        }
    }

    static func fromSignInFailure(condition: ErrorCondition?, detail: String? = nil) -> OnboardingAuthError {
        if let raw = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return .serverError(exactMessage: raw)
        }
        guard let condition else {
            return .friendly("Could not connect to the server. Verify the address and your internet connection.")
        }
        switch condition {
        case .not_authorized:
            return .friendly("Your account address or password did not match.")
        case .remote_server_not_found, .remote_server_timeout:
            return .friendly("Could not reach the server. Check the domain name and try again.")
        default:
            return .friendly("Sign in failed (\(condition.rawValue)).")
        }
    }
}

// MARK: - Registration Session

@MainActor
final class XMPPRegistrationController {
    private var task: InBandRegistrationModule.AccountRegistrationTask?
    private var currentForm: JabberDataElement?
    private var pendingCertificateDecision: ((Bool) -> Void)?

    struct FormSnapshot {
        let instructions: String?
        let requiresEmail: Bool
        let isUsernameLocked: Bool
        let initialUsername: String
    }

    func fetchForm(
        domain: String,
        preauth: String?,
        suggestedUsername: String?,
        onCertificateError: @escaping (SslCertificateInfo, @escaping (Bool) -> Void) -> Void
    ) async throws -> FormSnapshot {
        SocketConnector.tlsProcessorFactory = { OpenSSLSocketTLSProcessor() }

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let finish: (Result<FormSnapshot, Error>) -> Void = { result in
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }

            let regTask = InBandRegistrationModule.AccountRegistrationTask(
                client: nil,
                domainName: domain,
                preauth: preauth,
                onForm: { [weak self] form, _, _ in
                    Task { @MainActor in
                        self?.currentForm = form
                        let usernameField = form.getField(named: "username") as? TextSingleField
                        let initialUser = (usernameField?.value?.isEmpty == false ? usernameField?.value : suggestedUsername) ?? ""
                        let requiresEmail = form.visibleFieldNames.contains("email")
                        let instructionsText = form.instructions?.compactMap { $0 }.joined(separator: "\n")
                        finish(.success(FormSnapshot(
                            instructions: instructionsText?.isEmpty == false ? instructionsText : nil,
                            requiresEmail: requiresEmail,
                            isUsernameLocked: (suggestedUsername?.isEmpty == false && usernameField?.value == suggestedUsername),
                            initialUsername: initialUser
                        )))
                    }
                },
                sslCertificateValidator: SslCertificateValidator.validateSslCertificate,
                onCertificateValidationError: { certInfo, accept in
                    Task { @MainActor in
                        onCertificateError(certInfo) { trusted in
                            if trusted {
                                accept()
                            } else {
                                finish(.failure(OnboardingAuthError.friendly("Connection cancelled because the server certificate was not trusted.")))
                            }
                        }
                    }
                },
                completionHandler: { result in
                    Task { @MainActor in
                        switch result {
                        case .success:
                            break
                        case .failure(let condition, let text):
                            finish(.failure(OnboardingAuthError.fromRegistrationFailure(condition: condition, serverText: text)))
                        }
                    }
                }
            )
            self.task = regTask
        }
    }

    func submit(
        domain: String,
        username: String,
        password: String,
        email: String?,
        preauth: String?,
        onCertificateError: @escaping (SslCertificateInfo, @escaping (Bool) -> Void) -> Void
    ) async throws -> SslCertificateInfo? {
        SocketConnector.tlsProcessorFactory = { OpenSSLSocketTLSProcessor() }

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let finish: (Result<SslCertificateInfo?, Error>) -> Void = { result in
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }

            let submitTask = InBandRegistrationModule.AccountRegistrationTask(
                client: nil,
                domainName: domain,
                preauth: preauth,
                onForm: { form, _, regTask in
                    if let userField = form.getField(named: "username") as? TextSingleField {
                        userField.value = username
                    }
                    if let passField = form.getField(named: "password") as? TextPrivateField {
                        passField.value = password
                    } else if let passText = form.getField(named: "password") as? TextSingleField {
                        passText.value = password
                    }
                    if let email, !email.isEmpty, let emailField = form.getField(named: "email") as? TextSingleField {
                        emailField.value = email
                    }
                    regTask.submit(form: form)
                },
                sslCertificateValidator: SslCertificateValidator.validateSslCertificate,
                onCertificateValidationError: { certInfo, accept in
                    Task { @MainActor in
                        onCertificateError(certInfo) { trusted in
                            if trusted {
                                accept()
                            } else {
                                finish(.failure(OnboardingAuthError.friendly("Connection cancelled because the server certificate was not trusted.")))
                            }
                        }
                    }
                },
                completionHandler: { [weak self] result in
                    let cert = self?.task?.getAcceptedCertificate()
                    Task { @MainActor in
                        switch result {
                        case .success:
                            finish(.success(cert))
                        case .failure(let condition, let text):
                            finish(.failure(OnboardingAuthError.fromRegistrationFailure(condition: condition, serverText: text)))
                        }
                    }
                }
            )
            self.task = submitTask
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        currentForm = nil
        pendingCertificateDecision = nil
    }
}

// MARK: - Sign In Validator

final class XMPPSignInValidator: EventHandler {
    private var client: XMPPClient?
    private let queue = DispatchQueue(label: "snikket.signin.validator")
    private var completion: ((Result<SslCertificateInfo?, OnboardingAuthError>) -> Void)?
    private var onCertPrompt: ((SslCertificateInfo, @escaping (Bool) -> Void) -> Void)?
    private var acceptedCertificate: SslCertificateInfo?
    private var pendingCredentials: (BareJID, String)?

    func validate(
        jid: BareJID,
        password: String,
        onCertificateError: @escaping (SslCertificateInfo, @escaping (Bool) -> Void) -> Void
    ) async throws -> SslCertificateInfo? {
        SocketConnector.tlsProcessorFactory = { OpenSSLSocketTLSProcessor() }
        self.onCertPrompt = onCertificateError
        self.pendingCredentials = (jid, password)

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            self.completion = { [weak self] result in
                self?.cleanup()
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }
            self.startClient(jid: jid, password: password)
        }
    }

    private func startClient(jid: BareJID, password: String) {
        let xmppClient = XMPPClient()
        _ = xmppClient.modulesManager.register(StreamFeaturesModule())
        _ = xmppClient.modulesManager.register(SaslModule())
        _ = xmppClient.modulesManager.register(AuthModule())
        SslCertificateValidator.registerSslCertificateValidator(xmppClient.sessionObject)
        if let accepted = acceptedCertificate {
            SslCertificateValidator.setAcceptedSslCertificate(
                xmppClient.sessionObject,
                fingerprint: accepted.details.fingerprintSha1
            )
        }
        xmppClient.eventBus.register(
            handler: self,
            for: SaslModule.SaslAuthSuccessEvent.TYPE,
            SaslModule.SaslAuthFailedEvent.TYPE,
            SocketConnector.DisconnectedEvent.TYPE,
            SocketConnector.CertificateErrorEvent.TYPE
        )
        self.client = xmppClient
        xmppClient.connectionConfiguration.setUserJID(jid)
        xmppClient.connectionConfiguration.setUserPassword(password)
        xmppClient.login()
    }

    func handle(event: Event) {
        queue.async { [weak self] in
            guard let self else { return }
            switch event {
            case is SaslModule.SaslAuthSuccessEvent:
                let cert = self.acceptedCertificate
                let cb = self.completion
                self.completion = nil
                DispatchQueue.main.async { cb?(.success(cert)) }

            case let failed as SaslModule.SaslAuthFailedEvent:
                let cb = self.completion
                self.completion = nil
                let raw = failed.error.rawValue
                let err: OnboardingAuthError = failed.error == .not_authorized
                    ? .fromSignInFailure(condition: .not_authorized)
                    : .serverError(exactMessage: "Authentication failed: \(raw)")
                DispatchQueue.main.async { cb?(.failure(err)) }

            case let certEvent as SocketConnector.CertificateErrorEvent:
                guard let trust = certEvent.trust, let prompt = self.onCertPrompt else {
                    let cb = self.completion
                    self.completion = nil
                    DispatchQueue.main.async { cb?(.failure(.fromSignInFailure(condition: .remote_server_not_found))) }
                    return
                }
                let certInfo = SslCertificateInfo(trust: trust)
                self.client?.disconnect(true)
                DispatchQueue.main.async {
                    prompt(certInfo) { [weak self] accepted in
                        guard let self else { return }
                        if accepted, let creds = self.pendingCredentials {
                            self.acceptedCertificate = certInfo
                            self.startClient(jid: creds.0, password: creds.1)
                        } else {
                            let cb = self.completion
                            self.completion = nil
                            cb?(.failure(.friendly("Connection cancelled because the server certificate was not trusted.")))
                        }
                    }
                }

            case is SocketConnector.DisconnectedEvent:
                guard let cb = self.completion else { return }
                self.completion = nil
                DispatchQueue.main.async {
                    cb(.failure(.fromSignInFailure(condition: .remote_server_not_found)))
                }

            default:
                break
            }
        }
    }

    func cleanup() {
        if let c = client {
            c.disconnect(true)
            c.eventBus.unregister(
                handler: self,
                for: SaslModule.SaslAuthSuccessEvent.TYPE,
                SaslModule.SaslAuthFailedEvent.TYPE,
                SocketConnector.DisconnectedEvent.TYPE,
                SocketConnector.CertificateErrorEvent.TYPE
            )
        }
        client = nil
    }
}
