import Foundation

extension MeetingAI {
    func respond<T: Decodable>(
        instructions: String, input: Any, name: String, output: [String: Any], example: [String: Any]
    ) async throws -> T {
        let service = credentials.textService ?? TextService(
            provider: .openAI, model: TextProvider.openAI.defaultModel, key: credentials.openAI
        )
        let inputText = String(decoding: try JSONSerialization.data(withJSONObject: input), as: UTF8.self)
        var body: [String: Any] = ["model": service.model]
        let endpoint: URL
        var headers: [String: String] = [:]

        switch service.provider {
        case .openAI:
            endpoint = URL(string: "https://api.openai.com/v1/responses")!
            headers["Authorization"] = "Bearer \(service.key)"
            headers["OpenAI-Safety-Identifier"] = credentials.installation
            body["store"] = false
            if service.model == TextProvider.openAI.defaultModel { body["reasoning"] = ["effort": "none"] }
            body["instructions"] = instructions
            body["input"] = inputText
            body["text"] = ["format": ["type": "json_schema", "name": name, "schema": output, "strict": true]]
        case .claude:
            endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
            headers["x-api-key"] = service.key
            headers["anthropic-version"] = "2023-06-01"
            body["system"] = instructions
            body["messages"] = [["role": "user", "content": inputText]]
            body["max_tokens"] = name == "live_caption" ? 1_024 : 16_384
            var outputConfig: [String: Any] = ["format": ["type": "json_schema", "schema": output]]
            if service.model == TextProvider.claude.defaultModel { outputConfig["effort"] = "low" }
            body["output_config"] = outputConfig
        case .deepseek, .custom:
            guard let url = service.provider == .deepseek
                    ? URL(string: "https://api.deepseek.com/chat/completions") : service.endpoint else {
                throw ActaError.message("Configura la URL de tu API compatible en Ajustes.")
            }
            endpoint = url
            if !service.key.isEmpty { headers["Authorization"] = "Bearer \(service.key)" }
            let schemaText = String(decoding: try JSONSerialization.data(withJSONObject: output, options: .sortedKeys), as: UTF8.self)
            let exampleText = String(decoding: try JSONSerialization.data(withJSONObject: example, options: .sortedKeys), as: UTF8.self)
            body["messages"] = [
                ["role": "system", "content": """
                    \(instructions)
                    Return only a JSON object matching this schema: \(schemaText)
                    Example of the format: \(exampleText)
                    """],
                ["role": "user", "content": inputText],
            ]
            if service.provider == .deepseek {
                body["response_format"] = ["type": "json_object"]
                body["reasoning_effort"] = "none"
                body["max_tokens"] = name == "live_caption" ? 1_024 : 16_384
            }
        }

        var request = URLRequest(url: endpoint, timeoutInterval: name == "live_caption" ? 15 : 180)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.data(for: request, delegate: RejectRedirects())
        try validate(response, provider: service.provider.name)
        guard let text = responseText(bytes, from: service.provider)?.trimmed, !text.isEmpty,
              let value = try? JSONDecoder().decode(T.self, from: Data(unfencedJSON(text).utf8)) else {
            throw ActaError.message("\(service.provider.name) devolvió contenido incompleto o con un formato incompatible.")
        }
        return value
    }

    private func responseText(_ data: Data, from provider: TextProvider) -> String? {
        struct Block: Decodable {
            let type: String
            let text: String?
        }
        struct OpenAIResponse: Decodable {
            struct Item: Decodable { let content: [Block]? }
            let status: String
            let output: [Item]
        }
        struct ClaudeResponse: Decodable {
            let stop_reason: String?
            let content: [Block]
        }
        struct ChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let finish_reason: String?
                let message: Message
            }
            let choices: [Choice]
        }
        let decoder = JSONDecoder()
        switch provider {
        case .openAI:
            guard let result = try? decoder.decode(OpenAIResponse.self, from: data), result.status == "completed" else { return nil }
            return result.output.flatMap { $0.content ?? [] }.filter { $0.type == "output_text" }.compactMap(\.text).joined()
        case .claude:
            guard let result = try? decoder.decode(ClaudeResponse.self, from: data), result.stop_reason == "end_turn" else { return nil }
            return result.content.filter { $0.type == "text" }.compactMap(\.text).joined()
        case .deepseek, .custom:
            guard let choice = (try? decoder.decode(ChatResponse.self, from: data))?.choices.first,
                  choice.finish_reason == "stop" || choice.finish_reason == nil else { return nil }
            return choice.message.content
        }
    }

    private func unfencedJSON(_ text: String) -> String {
        guard text.hasPrefix("```"), text.hasSuffix("```"), let newline = text.firstIndex(of: "\n") else { return text }
        return String(text[text.index(after: newline)...].dropLast(3)).trimmed
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
