import Foundation

public struct TranslationFailure: Equatable, Identifiable {
    public enum Action: Equatable {
        case apiSettings, accessibilitySettings, modelSettings, readingSettings

        public var diagnosticPrefix: String {
            switch self {
            case .apiSettings: return "api_error"
            case .accessibilitySettings: return "permission_error"
            case .modelSettings: return "local_error"
            case .readingSettings: return "reading_error"
            }
        }
    }
    public let id: UUID
    public let title: String
    public let message: String
    public let code: String
    public let action: Action
    public init(title: String, message: String, code: String, action: Action = .apiSettings) {
        self.id = UUID(); self.title = title; self.message = message; self.code = code; self.action = action
    }
}

/// Stores only numeric transport/status information, never a URL query, request,
/// response body or credential. Accessibility errors are deliberately separate.
public enum TranslationAPIError: Error, LocalizedError, Equatable {
    case unavailable(Int)
    case http(status: Int, streaming: Bool)

    public var presentation: TranslationFailure {
        switch self {
        case .unavailable(let code):
            let message: String
            switch URLError.Code(rawValue: code) {
            case .timedOut:
                message = "The API server did not respond in time. Check that it is running and the model is ready, or try again later."
            case .networkConnectionLost:
                message = "The connection to the API was interrupted. The partial translation was not pasted. Check the server and your connection."
            case .notConnectedToInternet:
                message = "Cannot establish a network connection to the API. Check your network and whether the specified server is available."
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                message = "Could not connect securely to the API. Check HTTPS and the server certificate. Do not disable certificate verification."
            default:
                message = "Cannot connect to the translation API. Check that the server is running and that the address and port in settings are correct. This also applies to local OpenAI-compatible servers."
            }
            return .init(title: "OpenAI API is unavailable", message: message + "\n\nNetwork code: \(code).", code: "url_\(code)")
        case .http(let status, let streaming):
            let title: String, message: String
            switch status {
            case 401, 403:
                title = "API access denied"
                message = "Check your API key and permissions for the selected model."
            case 404:
                title = "API or model not found"
                message = "Check the full endpoint URL and model name in settings."
            case 429:
                title = "API limit exceeded"
                message = "The server rejected the request because a limit was reached. Wait and check your account or server limits."
            case 500...599:
                title = "OpenAI API is unavailable"
                message = "The API server reported an error. Try again later or check that your server is working."
            case 300...399:
                title = "API request redirected"
                message = "The redirect was blocked for security reasons. Enter the final endpoint URL."
            default:
                title = "OpenAI API error"
                message = "Check the address, model, and server settings."
            }
            let hint = streaming && [400, 422].contains(status) ? "\nIf the API does not support SSE, turn off streaming in settings." : ""
            return .init(title: title, message: message + "\n\nHTTP \(status)." + hint, code: "http_\(status)")
        }
    }
    public var errorDescription: String? { presentation.message }
    public var logFields: [String: String] {
        switch self {
        case .unavailable(let code): return ["category": "api_unavailable", "domain": NSURLErrorDomain, "code": "\(code)"]
        case .http(let status, _): return ["category": "api_http", "http_status": "\(status)"]
        }
    }
}
