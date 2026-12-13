import Foundation

enum AudioProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case openAI, whisper

    var id: Self { self }
    var name: String { self == .openAI ? "OpenAI" : "Whisper local" }

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        if value == "deepgram" {
            self = .whisper
        } else if let provider = Self(rawValue: value) {
            self = provider
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown audio provider"))
        }
    }
}

enum TextProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case openAI, deepseek, claude, custom

    var id: Self { self }

    var name: String {
        switch self {
        case .openAI: "OpenAI"
        case .deepseek: "DeepSeek"
        case .claude: "Claude"
        case .custom: "API compatible con OpenAI"
        }
    }

    var defaultModel: String {
        switch self {
        case .openAI: "gpt-6-luna"
        case .deepseek: "deepseek-flash"
        case .claude: "claude-haiku-5-5"
        case .custom: ""
        }
    }
}

struct ProviderSettings: Codable, Sendable {
    var audio: AudioProvider = .whisper
    var text: TextProvider = .openAI
    var models: [TextProvider: String] = [:]
    var customURL = ""

    func model(for provider: TextProvider) -> String {
        let value = models[provider]?.trimmed ?? ""
        return value.isEmpty ? provider.defaultModel : value
    }

    func textService(keys: ProviderKeys) throws -> TextService {
        var endpoint: URL?
        switch text {
        case .openAI:
            try require(keys.openAI, for: text.name)
        case .deepseek:
            try require(keys.deepseek, for: text.name)
        case .claude:
            try require(keys.claude, for: text.name)
        case .custom:
            endpoint = try Self.customEndpoint(customURL)
            guard !model(for: .custom).isEmpty else {
                throw ActaError.message("Indica el ID del modelo de tu API compatible en Ajustes.")
            }
        }
        return TextService(provider: text, model: model(for: text), key: keys.key(for: text), endpoint: endpoint)
    }

    func validateAudio(keys: ProviderKeys) throws {
        switch audio {
        case .openAI: try require(keys.openAI, for: audio.name)
        case .whisper: _ = try Whisper.local()
        }
    }

    static func customEndpoint(_ address: String) throws -> URL {
        guard var components = URLComponents(string: address.trimmed),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.scheme?.lowercased() == "https" ||
                (components.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)) else {
            throw ActaError.message("Indica una URL HTTPS para la API compatible. HTTP está disponible en localhost.")
        }
        let path = "/" + components.percentEncodedPath.split(separator: "/").joined(separator: "/")
        components.percentEncodedPath = path.hasSuffix("/chat/completions")
            ? path : path == "/" ? "/chat/completions" : path + "/chat/completions"
        guard let url = components.url else {
            throw ActaError.message("La URL de la API compatible no es válida.")
        }
        return url
    }

    private func require(_ key: String, for provider: String) throws {
        if key.isEmpty { throw ActaError.message("Añade la clave de \(provider) en Ajustes.") }
    }
}

struct ProviderKeys: Sendable {
    var openAI = ""
    var deepseek = ""
    var claude = ""
    var custom = ""

    func key(for provider: TextProvider) -> String {
        switch provider {
        case .openAI: openAI
        case .deepseek: deepseek
        case .claude: claude
        case .custom: custom
        }
    }
}

struct TextService: Sendable {
    let provider: TextProvider
    let model: String
    let key: String
    var endpoint: URL?

    var identity: String {
        [provider.rawValue, model, endpoint?.absoluteString ?? ""].joined(separator: "|")
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
