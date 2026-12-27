//
// InviteParser.swift
//
// Parses plain server domains, full handles, xmpp: URIs, https:// invite links
// (with RFC 8288 Link header + HTML fallback), and pasted share messages.
// ZERO hardcoded default server domains.
//

import Foundation

enum InviteAction: String, Hashable, Sendable {
    case register
    case roster
    case join
    case message
}

enum ParsedInvite: Equatable, Hashable, Sendable {
    /// A bare server domain (e.g. "chat.example.org")
    case serverDomain(String)

    /// A full account handle (e.g. "alice@chat.example.org")
    case accountHandle(localPart: String, domain: String)

    /// A parsed xmpp: URI (e.g. xmpp:alice@example.org?roster;preauth=XYZ;ibr=y)
    case xmppURI(
        jid: String,
        localPart: String?,
        domain: String,
        action: InviteAction?,
        preauth: String?,
        ibr: Bool,
        name: String?,
        password: String?
    )

    /// An https:// (or http://) invite link that must be resolved via RFC 8288 Link header / HTML
    case webInviteURL(URL)

    var domain: String? {
        switch self {
        case .serverDomain(let domain): return domain
        case .accountHandle(_, let domain): return domain
        case .xmppURI(_, _, let domain, _, _, _, _, _): return domain
        case .webInviteURL(let url): return url.host
        }
    }

    var inviterJid: String? {
        switch self {
        case .xmppURI(let jid, let localPart, _, let action, _, _, _, _):
            if action == .roster, localPart != nil {
                return jid
            }
            return nil
        default:
            return nil
        }
    }
}

enum InviteResolutionError: LocalizedError, Equatable, Sendable {
    case emptyInput
    case invalidFormat
    case networkFailure(String)
    case noXmppInviteFound

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Enter a server address, handle, or invite link."
        case .invalidFormat:
            return "That doesn't look like a valid server address, handle, or invite link."
        case .networkFailure(let detail):
            return "Could not reach invite link: \(detail)"
        case .noXmppInviteFound:
            return "This link does not contain a valid Snikket or XMPP invitation."
        }
    }
}

struct InviteHTTPResponse: Sendable {
    let statusCode: Int
    let linkHeader: String?
    let bodyString: String?
}

protocol InviteURLFetching: Sendable {
    func fetchInvite(url: URL) async throws -> InviteHTTPResponse
}

struct URLSessionInviteFetcher: InviteURLFetching {
    func fetchInvite(url: URL) async throws -> InviteHTTPResponse {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("text/html, application/xhtml+xml;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw InviteResolutionError.networkFailure("Invalid server response")
        }
        let linkHeader = http.value(forHTTPHeaderField: "Link")
        let bodyString = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        return InviteHTTPResponse(statusCode: http.statusCode, linkHeader: linkHeader, bodyString: bodyString)
    }
}

enum InviteParser {
    /// Parses arbitrary user input: plain domain, handle, xmpp: URI, https:// invite link,
    /// or a pasted multi-line share message containing an invite URL.
    static func parse(_ rawInput: String) -> ParsedInvite? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Direct xmpp: URI
        if trimmed.lowercased().hasPrefix("xmpp:") {
            return parseXmppURI(trimmed)
        }

        // 2. Direct http(s):// URL
        if let directURL = parseSingleWebURL(trimmed) {
            return .webInviteURL(directURL)
        }

        // 3. Pasted share text containing an xmpp: URI or https:// invite link
        if let embeddedXmpp = extractFirstXmppURI(from: trimmed) {
            return parseXmppURI(embeddedXmpp)
        }
        if let embeddedURL = extractFirstWebURL(from: trimmed) {
            return .webInviteURL(embeddedURL)
        }

        // 4. Full handle: local@domain (strip optional leading @)
        let candidate = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        if candidate.contains("@") && !candidate.contains(" ") {
            let parts = candidate.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                let local = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                let domain = normalizeDomain(String(parts[1]))
                if !local.isEmpty, isValidDomain(domain) {
                    return .accountHandle(localPart: local, domain: domain)
                }
            }
            return nil
        }

        // 5. Plain domain
        let normalized = normalizeDomain(candidate)
        if isValidDomain(normalized) {
            return .serverDomain(normalized)
        }

        return nil
    }

    static func parseXmppURI(_ raw: String) -> ParsedInvite? {
        let cleaned = decodeHTMLEntities(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard cleaned.lowercased().hasPrefix("xmpp:") else { return nil }

        let withoutScheme = String(cleaned.dropFirst(5))
        guard !withoutScheme.hasPrefix("//") else {
            // Authority-bearing xmpp://user@host/jid isn't standard invite format; strip leading //
            let stripped = String(withoutScheme.drop(while: { $0 == "/" }))
            return parseXmppBody(stripped)
        }
        return parseXmppBody(withoutScheme)
    }

    private static func parseXmppBody(_ body: String) -> ParsedInvite? {
        let parts = body.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(parts[0]).removingPercentEncoding ?? String(parts[0])
        let trimmedJid = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmedJid.isEmpty else { return nil }

        let localPart: String?
        let domain: String
        if let atIdx = trimmedJid.firstIndex(of: "@") {
            let local = String(trimmedJid[..<atIdx])
            let dom = normalizeDomain(String(trimmedJid[trimmedJid.index(after: atIdx)...]))
            guard !local.isEmpty, isValidDomain(dom) else { return nil }
            localPart = local
            domain = dom
        } else {
            let dom = normalizeDomain(trimmedJid)
            guard isValidDomain(dom) else { return nil }
            localPart = nil
            domain = dom
        }

        var action: InviteAction?
        var params: [String: String] = [:]

        if parts.count == 2 {
            let query = String(parts[1])
            let segments = query.split(separator: ";")
            for (index, segment) in segments.enumerated() {
                if let eqIdx = segment.firstIndex(of: "=") {
                    let key = String(segment[..<eqIdx]).lowercased()
                    let rawVal = String(segment[segment.index(after: eqIdx)...])
                    let val = rawVal.removingPercentEncoding ?? rawVal
                    params[key] = val
                } else if index == 0 {
                    action = InviteAction(rawValue: String(segment).lowercased())
                }
            }
        }

        let jid = localPart.map { "\($0)@\(domain)" } ?? domain
        let ibr = (params["ibr"]?.lowercased() == "y" || params["ibr"]?.lowercased() == "true" || params["ibr"] == "1")
        return .xmppURI(
            jid: jid,
            localPart: localPart,
            domain: domain,
            action: action,
            preauth: params["preauth"],
            ibr: ibr,
            name: params["name"],
            password: params["password"]
        )
    }

    /// Resolves an https:// invite URL using RFC 8288 Link headers first, then HTML fallback.
    static func resolveWebInvite(
        _ url: URL,
        fetcher: any InviteURLFetching = URLSessionInviteFetcher()
    ) async throws -> ParsedInvite {
        let response: InviteHTTPResponse
        do {
            response = try await fetcher.fetchInvite(url: url)
        } catch let error as InviteResolutionError {
            throw error
        } catch {
            throw InviteResolutionError.networkFailure(error.localizedDescription)
        }

        guard (200...299).contains(response.statusCode) else {
            throw InviteResolutionError.networkFailure("HTTP \(response.statusCode)")
        }

        // 1. RFC 8288 Link header: e.g. <xmpp:example.org?register;preauth=abc>; rel="alternate"
        if let linkHeader = response.linkHeader,
           let xmppFromHeader = extractXmppFromRFC8288LinkHeader(linkHeader),
           let parsed = parseXmppURI(xmppFromHeader) {
            return parsed
        }

        // 2. HTML fallback (<link href="xmpp:...">, <a href="xmpp:...">, or inline xmpp: URI)
        if let html = response.bodyString,
           let xmppFromHTML = extractXmppFromHTML(html),
           let parsed = parseXmppURI(xmppFromHTML) {
            return parsed
        }

        throw InviteResolutionError.noXmppInviteFound
    }

    static func extractXmppFromRFC8288LinkHeader(_ header: String) -> String? {
        // Parse all <...> target URIs in a comma-separated RFC 8288 Link header
        var index = header.startIndex
        while index < header.endIndex {
            guard let open = header[index...].firstIndex(of: "<"),
                  let close = header[open...].firstIndex(of: ">") else {
                break
            }
            let candidate = String(header[header.index(after: open)..<close])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.lowercased().hasPrefix("xmpp:") {
                return candidate
            }
            index = header.index(after: close)
        }
        return nil
    }

    static func extractXmppFromHTML(_ html: String) -> String? {
        let pattern = #"href\s*=\s*["'](xmpp:[^"'\s<>]+)["']"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let ns = html as NSString
            let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
            for match in matches where match.numberOfRanges >= 2 {
                let raw = ns.substring(with: match.range(at: 1))
                let decoded = decodeHTMLEntities(raw)
                if decoded.lowercased().hasPrefix("xmpp:") {
                    return decoded
                }
            }
        }
        return extractFirstXmppURI(from: html)
    }

    static func extractFirstXmppURI(from text: String) -> String? {
        let pattern = #"xmpp:[^\s"'<>()\]\[]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let raw = ns.substring(with: match.range)
        return trimTrailingPunctuation(decodeHTMLEntities(raw))
    }

    static func extractFirstWebURL(from text: String) -> URL? {
        let pattern = #"https?://[^\s"'<>()\]\[]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let raw = trimTrailingPunctuation(ns.substring(with: match.range))
        guard let url = URL(string: raw), let host = url.host, isValidDomain(host) else {
            return nil
        }
        return url
    }

    private static func parseSingleWebURL(_ text: String) -> URL? {
        guard !text.contains(where: { $0.isWhitespace }) else { return nil }
        let lower = text.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") else { return nil }
        guard let url = URL(string: text), let host = url.host, isValidDomain(host) else { return nil }
        return url
    }

    static func normalizeDomain(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("https://") { s = String(s.dropFirst(8)) }
        if s.hasPrefix("http://") { s = String(s.dropFirst(7)) }
        if let slashIdx = s.firstIndex(of: "/") {
            s = String(s[..<slashIdx])
        }
        if let colonIdx = s.firstIndex(of: ":") {
            s = String(s[..<colonIdx])
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    static func isValidDomain(_ domain: String) -> Bool {
        guard !domain.isEmpty, domain.count <= 253, domain.contains(".") else { return false }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { return false }
            guard !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
            guard label.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        }
        guard let tld = labels.last, tld.count >= 2 else { return false }
        return true
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }

    private static func trimTrailingPunctuation(_ text: String) -> String {
        let trailing = CharacterSet(charactersIn: ".,!?:;")
        var result = text
        while let last = result.unicodeScalars.last, trailing.contains(last) {
            result.removeLast()
        }
        return result
    }
}
