//
//  EventSigningService.swift
//  Comingle
//
//  Unified signing service that supports both local and external (DIP-05) signing.
//

import Foundation
import NostrSDK

/// A service that handles event signing, supporting both local keypair
/// signing and external signer (DIP-05) delegation to Damus.
@MainActor
class EventSigningService: ObservableObject {

    static let shared = EventSigningService()

    /// Whether external signing is currently enabled.
    var useExternalSigner: Bool {
        UserDefaults.standard.bool(forKey: "useExternalSigner")
    }

    /// Whether signing is available (either local keypair or external signer).
    func canSign(appState: AppState) -> Bool {
        if appState.keypair != nil {
            return true
        }
        return useExternalSigner && ExternalSigner.shared.isSignerAvailable
    }

    /// Signs an event using the appropriate method (local or external).
    ///
    /// - Parameters:
    ///   - unsignedEventJSON: The unsigned event as JSON string.
    ///   - keypair: Optional local keypair for signing.
    ///   - completion: Called with the signed event or error.
    func signEvent(
        unsignedEventJSON: String,
        keypair: Keypair?,
        completion: @escaping (Result<NostrEvent, EventSigningError>) -> Void
    ) {
        // If we have a local keypair, use it
        if let keypair = keypair {
            signLocally(unsignedEventJSON: unsignedEventJSON, keypair: keypair, completion: completion)
            return
        }

        // Otherwise, try external signer
        if useExternalSigner {
            signExternally(unsignedEventJSON: unsignedEventJSON, completion: completion)
            return
        }

        completion(.failure(.noSigningMethod))
    }

    // MARK: - Local Signing

    private func signLocally(
        unsignedEventJSON: String,
        keypair: Keypair,
        completion: @escaping (Result<NostrEvent, EventSigningError>) -> Void
    ) {
        guard let eventData = unsignedEventJSON.data(using: .utf8) else {
            completion(.failure(.invalidEventJSON))
            return
        }

        // Parse unsigned event and sign it
        // NostrSDK's events are already signed when created with signedBy:
        // So for local signing, the caller should use the normal EventCreating methods
        // This path is mainly for external signing fallback
        completion(.failure(.localSigningRequiresKeypair))
    }

    // MARK: - External Signing

    private func signExternally(
        unsignedEventJSON: String,
        completion: @escaping (Result<NostrEvent, EventSigningError>) -> Void
    ) {
        guard ExternalSigner.shared.isSignerAvailable else {
            completion(.failure(.externalSignerNotAvailable))
            return
        }

        ExternalSigner.shared.requestSignEvent(eventJSON: unsignedEventJSON) { result in
            switch result {
            case .success(let event):
                completion(.success(event))
            case .failure(let error):
                completion(.failure(.externalSignerError(error)))
            }
        }
    }
}

// MARK: - Signing Helpers for Views

extension EventSigningService {

    /// Checks if the user should use external signing.
    ///
    /// Returns true if:
    /// - External signer is enabled in settings
    /// - User doesn't have a local keypair
    /// - External signer (Damus) is available
    func shouldUseExternalSigner(appState: AppState) -> Bool {
        guard appState.keypair == nil else {
            return false // Use local keypair if available
        }
        return useExternalSigner && ExternalSigner.shared.isSignerAvailable
    }

    /// Returns the signing method description for UI display.
    func signingMethodDescription(appState: AppState) -> String {
        if appState.keypair != nil {
            return String(localized: "Local signing", comment: "Description of local signing method")
        } else if shouldUseExternalSigner(appState: appState) {
            return String(localized: "Damus (external)", comment: "Description of external signing via Damus")
        } else {
            return String(localized: "No signing available", comment: "Description when no signing method is available")
        }
    }
}

// MARK: - Error Types

/// Errors that can occur during event signing.
enum EventSigningError: Error, LocalizedError {
    case noSigningMethod
    case invalidEventJSON
    case localSigningRequiresKeypair
    case externalSignerNotAvailable
    case externalSignerError(ExternalSignerError)

    var errorDescription: String? {
        switch self {
        case .noSigningMethod:
            return String(localized: "No signing method available. Please sign in with a private key or enable external signer.", comment: "Error when no signing method is available")
        case .invalidEventJSON:
            return String(localized: "Invalid event data", comment: "Error when event JSON is invalid")
        case .localSigningRequiresKeypair:
            return String(localized: "Local signing requires a private key", comment: "Error when trying local sign without keypair")
        case .externalSignerNotAvailable:
            return String(localized: "External signer (Damus) is not available", comment: "Error when external signer is not installed")
        case .externalSignerError(let error):
            return error.errorDescription
        }
    }
}

// MARK: - Unsigned Event Builder

/// Helper for building unsigned event JSON for external signing.
struct UnsignedEventBuilder {

    /// Builds unsigned event JSON for a metadata event (kind 0).
    static func metadataEvent(
        name: String? = nil,
        displayName: String? = nil,
        about: String? = nil,
        pictureURL: URL? = nil,
        createdAt: Date = .now
    ) -> String? {
        var content: [String: String] = [:]
        if let name = name { content["name"] = name }
        if let displayName = displayName { content["display_name"] = displayName }
        if let about = about { content["about"] = about }
        if let pictureURL = pictureURL { content["picture"] = pictureURL.absoluteString }

        guard let contentData = try? JSONSerialization.data(withJSONObject: content),
              let contentString = String(data: contentData, encoding: .utf8) else {
            return nil
        }

        let event: [String: Any] = [
            "kind": 0,
            "created_at": Int(createdAt.timeIntervalSince1970),
            "tags": [] as [[String]],
            "content": contentString
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }

        return json
    }

    /// Builds unsigned event JSON for a follow list event (kind 3).
    static func followListEvent(
        pubkeys: [String],
        createdAt: Date = .now
    ) -> String? {
        let tags: [[String]] = pubkeys.map { ["p", $0] }

        let event: [String: Any] = [
            "kind": 3,
            "created_at": Int(createdAt.timeIntervalSince1970),
            "tags": tags,
            "content": ""
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }

        return json
    }

    /// Builds unsigned event JSON for a calendar event RSVP.
    static func calendarEventRSVP(
        identifier: String? = nil,
        calendarEventCoordinates: String,
        status: CalendarEventRSVPStatus,
        createdAt: Date = .now
    ) -> String? {
        var tags: [[String]] = [
            ["a", calendarEventCoordinates]
        ]

        if let identifier = identifier {
            tags.insert(["d", identifier], at: 0)
        } else {
            tags.insert(["d", UUID().uuidString], at: 0)
        }

        let event: [String: Any] = [
            "kind": EventKind.calendarEventRSVP.rawValue,
            "created_at": Int(createdAt.timeIntervalSince1970),
            "tags": tags,
            "content": status.rawValue
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }

        return json
    }

    /// Builds unsigned event JSON for a calendar list event.
    static func calendarListEvent(
        identifier: String,
        title: String,
        description: String? = nil,
        imageURL: URL? = nil,
        createdAt: Date = .now
    ) -> String? {
        var tags: [[String]] = [
            ["d", identifier],
            ["title", title]
        ]

        if let imageURL = imageURL {
            tags.append(["image", imageURL.absoluteString])
        }

        let event: [String: Any] = [
            "kind": EventKind.calendar.rawValue,
            "created_at": Int(createdAt.timeIntervalSince1970),
            "tags": tags,
            "content": description ?? ""
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }

        return json
    }

    /// Builds unsigned event JSON for a time-based calendar event.
    static func timeBasedCalendarEvent(
        identifier: String,
        title: String,
        startTimestamp: Date,
        endTimestamp: Date? = nil,
        startTimeZone: TimeZone? = nil,
        endTimeZone: TimeZone? = nil,
        locations: [String] = [],
        geohash: String? = nil,
        summary: String? = nil,
        imageURL: URL? = nil,
        hashtags: [String] = [],
        references: [URL] = [],
        createdAt: Date = .now
    ) -> String? {
        var tags: [[String]] = [
            ["d", identifier],
            ["title", title],
            ["start", String(Int(startTimestamp.timeIntervalSince1970))]
        ]

        if let endTimestamp = endTimestamp {
            tags.append(["end", String(Int(endTimestamp.timeIntervalSince1970))])
        }

        if let startTimeZone = startTimeZone {
            tags.append(["start_tzid", startTimeZone.identifier])
        }

        if let endTimeZone = endTimeZone {
            tags.append(["end_tzid", endTimeZone.identifier])
        }

        for location in locations {
            tags.append(["location", location])
        }

        if let geohash = geohash {
            tags.append(["g", geohash])
        }

        if let summary = summary {
            tags.append(["summary", summary])
        }

        if let imageURL = imageURL {
            tags.append(["image", imageURL.absoluteString])
        }

        for hashtag in hashtags {
            tags.append(["t", hashtag])
        }

        for reference in references {
            tags.append(["r", reference.absoluteString])
        }

        let event: [String: Any] = [
            "kind": EventKind.timeBasedCalendarEvent.rawValue,
            "created_at": Int(createdAt.timeIntervalSince1970),
            "tags": tags,
            "content": ""
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }

        return json
    }
}
