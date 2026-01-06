//
//  ExternalSigner.swift
//  Comingle
//
//  DIP-05 external signer client for delegating signing to Damus.
//

import Foundation
import NostrSDK

/// Manages communication with an external signer app (Damus) via DIP-05.
///
/// DIP-05 uses the `nostrsigner://` URL scheme to send signing requests
/// and receives results via a registered callback URL scheme.
@MainActor
class ExternalSigner: ObservableObject {

    static let shared = ExternalSigner()

    /// Pending signing requests awaiting callback.
    @Published private(set) var pendingRequests: [String: PendingSignRequest] = [:]

    /// The callback URL scheme for this app.
    static let callbackScheme = "comingle"

    /// The signer URL scheme (DIP-05).
    static let signerScheme = "nostrsigner"

    // MARK: - Request Building

    /// Builds a nostrsigner:// URL for signing an event.
    ///
    /// - Parameters:
    ///   - event: The unsigned event JSON to sign.
    ///   - requestId: Unique ID for tracking the request.
    /// - Returns: The nostrsigner:// URL, or nil if building fails.
    func buildSignEventURL(eventJSON: String, requestId: String) -> URL? {
        guard let encodedEvent = eventJSON.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) else {
            return nil
        }

        let callbackUrl = "\(Self.callbackScheme)://nostrsigner?requestId=\(requestId)"
        guard let encodedCallback = callbackUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }

        let urlString = "\(Self.signerScheme):\(encodedEvent)?type=sign_event&callbackUrl=\(encodedCallback)&returnType=event"
        return URL(string: urlString)
    }

    /// Builds a nostrsigner:// URL for getting the public key.
    ///
    /// - Parameter requestId: Unique ID for tracking the request.
    /// - Returns: The nostrsigner:// URL.
    func buildGetPublicKeyURL(requestId: String) -> URL? {
        let callbackUrl = "\(Self.callbackScheme)://nostrsigner?requestId=\(requestId)"
        guard let encodedCallback = callbackUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }

        let urlString = "\(Self.signerScheme):?type=get_public_key&callbackUrl=\(encodedCallback)"
        return URL(string: urlString)
    }

    // MARK: - Request Management

    /// Sends a signing request to the external signer.
    ///
    /// - Parameters:
    ///   - eventJSON: The unsigned event JSON.
    ///   - completion: Called with the signed event or error.
    /// - Returns: True if the request was sent, false if signer unavailable.
    @discardableResult
    func requestSignEvent(eventJSON: String, completion: @escaping (Result<NostrEvent, ExternalSignerError>) -> Void) -> Bool {
        let requestId = UUID().uuidString

        guard let url = buildSignEventURL(eventJSON: eventJSON, requestId: requestId) else {
            completion(.failure(.invalidRequest))
            return false
        }

        guard UIApplication.shared.canOpenURL(url) else {
            completion(.failure(.signerNotInstalled))
            return false
        }

        // Store pending request
        pendingRequests[requestId] = PendingSignRequest(
            id: requestId,
            type: .signEvent,
            completion: completion,
            createdAt: Date()
        )

        UIApplication.shared.open(url)
        return true
    }

    /// Sends a get_public_key request to the external signer.
    ///
    /// - Parameter completion: Called with the public key hex or error.
    /// - Returns: True if the request was sent, false if signer unavailable.
    @discardableResult
    func requestPublicKey(completion: @escaping (Result<String, ExternalSignerError>) -> Void) -> Bool {
        let requestId = UUID().uuidString

        guard let url = buildGetPublicKeyURL(requestId: requestId) else {
            completion(.failure(.invalidRequest))
            return false
        }

        guard UIApplication.shared.canOpenURL(url) else {
            completion(.failure(.signerNotInstalled))
            return false
        }

        // Store pending request with pubkey completion
        pendingRequests[requestId] = PendingSignRequest(
            id: requestId,
            type: .getPublicKey(completion),
            completion: { _ in },
            createdAt: Date()
        )

        UIApplication.shared.open(url)
        return true
    }

    // MARK: - Callback Handling

    /// Handles an incoming callback URL from the external signer.
    ///
    /// - Parameter url: The callback URL (comingle://nostrsigner?...).
    /// - Returns: True if the callback was handled.
    @discardableResult
    func handleCallback(url: URL) -> Bool {
        guard url.scheme == Self.callbackScheme,
              url.host == "nostrsigner" else {
            return false
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }

        let queryItems = components.queryItems ?? []

        // Get request ID
        guard let requestId = queryItems.first(where: { $0.name == "requestId" })?.value,
              let pendingRequest = pendingRequests[requestId] else {
            return false
        }

        // Remove from pending
        pendingRequests.removeValue(forKey: requestId)

        // Check for error
        if let error = queryItems.first(where: { $0.name == "error" })?.value {
            let isRejected = queryItems.first(where: { $0.name == "rejected" })?.value == "true"
            pendingRequest.completion(.failure(isRejected ? .userRejected : .signerError(error)))
            return true
        }

        // Handle based on request type
        switch pendingRequest.type {
        case .signEvent:
            // Get the signed event
            // Try base64-encoded first (preferred format)
            if let eventBase64 = queryItems.first(where: { $0.name == "event" })?.value,
               let eventData = Data(base64Encoded: eventBase64),
               let event = try? JSONDecoder().decode(NostrEvent.self, from: eventData) {
                pendingRequest.completion(.success(event))
            }
            // Fallback: try direct JSON (URLComponents already percent-decodes values)
            else if let eventJSON = queryItems.first(where: { $0.name == "event" })?.value,
                    let eventData = eventJSON.data(using: .utf8),
                    let event = try? JSONDecoder().decode(NostrEvent.self, from: eventData) {
                pendingRequest.completion(.success(event))
            } else {
                pendingRequest.completion(.failure(.invalidResponse))
            }

        case .getPublicKey(let pubkeyCompletion):
            if let result = queryItems.first(where: { $0.name == "result" })?.value {
                pubkeyCompletion(.success(result))
            } else {
                pubkeyCompletion(.failure(.invalidResponse))
            }
        }

        return true
    }

    /// Checks if an external signer is available.
    var isSignerAvailable: Bool {
        guard let url = URL(string: "\(Self.signerScheme):") else {
            return false
        }
        return UIApplication.shared.canOpenURL(url)
    }

    /// Cancels a pending request.
    func cancelRequest(id: String) {
        if let request = pendingRequests.removeValue(forKey: id) {
            request.completion(.failure(.cancelled))
        }
    }

    /// Cleans up stale pending requests (older than 5 minutes).
    func cleanupStaleRequests() {
        let staleThreshold = Date().addingTimeInterval(-300)
        for (id, request) in pendingRequests where request.createdAt < staleThreshold {
            pendingRequests.removeValue(forKey: id)
            request.completion(.failure(.timeout))
        }
    }
}

// MARK: - Supporting Types

/// A pending signing request awaiting callback.
struct PendingSignRequest {
    let id: String
    let type: PendingRequestType
    let completion: (Result<NostrEvent, ExternalSignerError>) -> Void
    let createdAt: Date
}

/// The type of pending request.
enum PendingRequestType {
    case signEvent
    case getPublicKey((Result<String, ExternalSignerError>) -> Void)
}

/// Errors from external signer operations.
enum ExternalSignerError: Error, LocalizedError {
    case signerNotInstalled
    case userRejected
    case invalidRequest
    case invalidResponse
    case signerError(String)
    case timeout
    case cancelled

    var errorDescription: String? {
        switch self {
        case .signerNotInstalled:
            return "External signer (Damus) is not installed"
        case .userRejected:
            return "User rejected the signing request"
        case .invalidRequest:
            return "Failed to build signing request"
        case .invalidResponse:
            return "Invalid response from signer"
        case .signerError(let message):
            return "Signer error: \(message)"
        case .timeout:
            return "Signing request timed out"
        case .cancelled:
            return "Signing request was cancelled"
        }
    }
}
