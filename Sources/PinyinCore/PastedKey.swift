import Foundation

/// What a paste holds when the user was asked for an API key.
public enum PastedKey: Equatable {
    case key(String)
    /// The website's shortened form of a key ("sk-12***ab"), or only the start of one.
    case incomplete
    case notAKey

    /// Finds the key in [text], which may carry a label, quotes or line breaks around it.
    public init(_ text: String) {
        let invisible = CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{2060}\u{FEFF}")
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.filter { !invisible.contains($0) }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let start = "(?<![A-Za-z0-9_.-])(sk-|AIza|AQ\\.)"
        if clean.range(of: start + "[A-Za-z0-9_.-]*(\\*|•|…|\\.\\.\\.)", options: .regularExpression) != nil {
            self = .incomplete
        } else if let found = clean.range(of: start + "[A-Za-z0-9_.-]{16,}", options: .regularExpression) {
            self = .key(String(clean[found]))
        } else if clean.range(of: "^" + start + "[A-Za-z0-9_.-]*$", options: .regularExpression) != nil {
            self = .incomplete
        } else if clean.range(of: "^[A-Za-z0-9_-]{24,}$", options: .regularExpression) != nil {
            // A form not known here: the provider will say.
            self = .key(clean)
        } else {
            self = .notAKey
        }
    }

    /// Whose key it looks like, to notice one pasted for the other service.
    public static func provider(of key: String) -> AIProviderKind? {
        if key.hasPrefix("AIza") || key.hasPrefix("AQ.") { return .gemini }
        return key.hasPrefix("sk-") ? .deepSeek : nil
    }
}

/// What the user has to put right when the AI service doesn't answer.
public enum AIProblem: Equatable {
    case key, credit, region, network, other

    public init(_ error: Error) {
        switch error as? AIError {
        case .timedOut, .offline: self = .network
        case let .http(code, reply):
            if AIClient.isRegionRefusal(code, reply) { self = .region }
            else if code == 402 { self = .credit }
            else if code == 401 || code == 403 || AIClient.isKeyRefusal(code, reply) { self = .key }
            else { self = .other }
        default: self = .other
        }
    }
}
