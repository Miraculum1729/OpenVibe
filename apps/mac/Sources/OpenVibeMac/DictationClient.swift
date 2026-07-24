import Foundation

struct DictationResponse: Decodable {
    let text: String
    let language: String?
    let latencyMs: Int?
}

struct AuditResponse: Decodable {
    let safe: Bool
    let reason: String
}

final class DictationClient {
    private var dictateEndpoint: URL {
        SettingsStore.shared.serverBaseURL().appendingPathComponent("v1/dictate")
    }
    private var polishEndpoint: URL {
        SettingsStore.shared.serverBaseURL().appendingPathComponent("v1/polish")
    }
    private var transcribeEndpoint: URL {
        SettingsStore.shared.serverBaseURL().appendingPathComponent("v1/transcribe")
    }
    private var auditEndpoint: URL {
        SettingsStore.shared.serverBaseURL().appendingPathComponent("v1/audit-command")
    }

    func dictate(audioURL: URL, activeApp: String?) async throws -> DictationResponse {
        var request = URLRequest(url: dictateEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 600

        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = try makeMultipartBody(
            boundary: boundary,
            fields: [
                "active_app": activeApp ?? "unknown",
                "chinese_variant": SettingsStore.shared.chineseVariant,
                "output_mode": SettingsStore.shared.outputMode,
                "model_mode": SettingsStore.shared.modelMode,
                "dictionary_terms": DictionaryStore.shared.promptTerms.joined(separator: "\n")
            ],
            audioURL: audioURL
        )

        return try await send(request)
    }

    func polish(text: String, activeApp: String?) async throws -> DictationResponse {
        var request = URLRequest(url: polishEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 600

        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = makeMultipartBody(
            boundary: boundary,
            fields: [
                "text": text,
                "active_app": activeApp ?? "unknown",
                "chinese_variant": SettingsStore.shared.chineseVariant,
                "output_mode": SettingsStore.shared.outputMode,
                "dictionary_terms": DictionaryStore.shared.promptTerms.joined(separator: "\n")
            ]
        )

        return try await send(request)
    }

    func transcribeDraft(audioURL: URL) async throws -> DictationResponse {
        var request = URLRequest(url: transcribeEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 120

        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = try makeMultipartBody(
            boundary: boundary,
            fields: [
                "chinese_variant": SettingsStore.shared.chineseVariant,
                "dictionary_terms": DictionaryStore.shared.promptTerms.joined(separator: "\n")
            ],
            audioURL: audioURL
        )

        return try await send(request)
    }

    func auditCommand(text: String) async throws -> AuditResponse {
        var request = URLRequest(url: auditEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30

        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = makeMultipartBody(boundary: boundary, fields: ["text": text])

        let data: Data
        let response: URLResponse
        (data, response) = try await URLSession.shared.data(for: request)

        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "No response body"
            throw NSError(domain: "OpenVibe", code: 1, userInfo: [NSLocalizedDescriptionKey: body])
        }
        return try JSONDecoder().decode(AuditResponse.self, from: data)
    }

    private func send(_ request: URLRequest) async throws -> DictationResponse {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            throw friendlyError(for: error)
        }

        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "No response body"
            throw NSError(domain: "OpenVibe", code: 1, userInfo: [NSLocalizedDescriptionKey: body])
        }
        return try JSONDecoder().decode(DictationResponse.self, from: data)
    }

    private func makeMultipartBody(boundary: String, fields: [String: String], audioURL: URL? = nil) throws -> Data {
        var body = makeFieldsMultipartBody(boundary: boundary, fields: fields)
        guard let audioURL else { return body }
        func append(_ string: String) {
            body.append(Data(string.utf8))
        }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"audio\"; filename=\"speech.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(try Data(contentsOf: audioURL))
        append("\r\n--\(boundary)--\r\n")

        return body
    }

    private func makeMultipartBody(boundary: String, fields: [String: String]) -> Data {
        var body = makeFieldsMultipartBody(boundary: boundary, fields: fields)
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }

    private func makeFieldsMultipartBody(boundary: String, fields: [String: String]) -> Data {
        var body = Data()
        func append(_ string: String) {
            body.append(Data(string.utf8))
        }

        for (name, value) in fields {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append("\(value)\r\n")
        }

        return body
    }

    private func friendlyError(for error: URLError) -> NSError {
        let message: String
        switch error.code {
        case .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet:
            let host = SettingsStore.shared.serverHost
            let port = SettingsStore.shared.serverPort
            message = "OpenVibe server is not running at http://\(host):\(port). Start it with ./scripts/run-server, or use ./scripts/run-mock-server for a quick connection test."
        case .timedOut:
            message = "OpenVibe server did not respond in time. Long dictations can take several minutes because OpenVibe transcribes multiple audio chunks and then polishes the merged result."
        default:
            message = error.localizedDescription
        }
        return NSError(domain: "OpenVibe", code: error.errorCode, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
