import Foundation

/// Resident devices request short-lived voice sessions from trusted infrastructure.
/// Provider API keys and AWS credentials must never be returned to or stored by the app.
struct VoiceSessionRequest: Codable, Equatable, Sendable {
    let provider: VoiceProvider
    let residentID: UUID
}

struct VoiceSessionDescriptor: Codable, Equatable, Sendable {
    let provider: VoiceProvider
    let sessionID: String
    let connectionURL: URL
    let ephemeralCredential: String
    let expiresAt: Date
}

protocol VoiceSessionBroker: Sendable {
    func createSession(
        request: VoiceSessionRequest,
        residentAccessToken: String
    ) async throws -> VoiceSessionDescriptor
}

struct HTTPVoiceSessionBroker: VoiceSessionBroker {
    let endpoint: URL
    private let session: URLSession

    init(endpoint: URL, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    func createSession(
        request: VoiceSessionRequest,
        residentAccessToken: String
    ) async throws -> VoiceSessionDescriptor {
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(residentAccessToken)", forHTTPHeaderField: "Authorization")
        urlRequest.httpBody = try JSONEncoder.voiceBroker.encode(request)

        let (data, response) = try await session.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse,
              200..<300 ~= httpResponse.statusCode else {
            throw VoiceSessionBrokerError.requestFailed
        }

        return try JSONDecoder.voiceBroker.decode(VoiceSessionDescriptor.self, from: data)
    }
}

enum VoiceSessionBrokerError: LocalizedError {
    case requestFailed

    var errorDescription: String? {
        "The secure voice session could not be created."
    }
}

private extension JSONEncoder {
    static var voiceBroker: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var voiceBroker: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
