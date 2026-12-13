import Foundation
import Security

enum CaptureMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case microphone, online

    var id: Self { self }

    var title: String {
        switch self {
        case .microphone: "Micrófono"
        case .online: "Micrófono y audio del Mac"
        }
    }
}

enum LiveLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case es, en

    var id: Self { self }
    var title: String { self == .es ? "Español" : "English" }
}

struct Profile: Codable, Sendable {
    var name = ""
    var context = ""
}

struct Passage: Identifiable, Codable, Sendable {
    var id: Int
    var start: Double
    var speaker: String
    var original: String
    var spanish: String?
    var english: String?
}

struct Citation: Codable, Sendable {
    var detail: String
    var passage: Int
}

struct Brief: Codable, Sendable {
    var summary: String
    var decisions: [Citation]
    var actions: [Citation]
    var personal: [Citation]
}

struct Meeting: Identifiable, Codable, Sendable {
    var id = UUID()
    var title: String
    var date = Date.now
    var mode: CaptureMode
    var language: LiveLanguage
    var profile: Profile
    var transcriptionProvider: AudioProvider?
    var startTimeZoneID: String?
    var isExample = false
    var processedFrames = 0
    var translationService: String?
    var passages: [Passage] = []
    var speakerNames: [String: String] = [:]
    var brief: Brief?

    func speakerName(_ speaker: String) -> String {
        speakerNames[speaker] ?? speaker
    }

    var isComplete: Bool { brief != nil }

    var name: String {
        // Earlier versions embedded the localized date in unnamed meetings.
        let legacyDefault = "Reunión del \(date.formatted(date: .abbreviated, time: .shortened))"
        return startTimeZoneID == nil && title == legacyDefault ? "Reunión" : title
    }

    var startStamp: String {
        let style = Date.VerbatimFormatStyle(
            format: "\(day: .twoDigits)/\(month: .twoDigits)/\(year: .defaultDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: Locale(identifier: "es"), timeZone: startTimeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current,
            calendar: Calendar(identifier: .gregorian)
        )
        return date.formatted(style)
    }

    var displayTitle: String {
        "\(name) · \(startStamp)"
    }

    var markdownFilename: String {
        let safeTitle = displayTitle.components(separatedBy: CharacterSet(charactersIn: "/:").union(.newlines))
            .joined(separator: "-")
        return safeTitle + ".md"
    }

    var markdown: String {
        var lines = ["# \(displayTitle)", ""]
        if let brief {
            lines += ["## Resumen", brief.summary, ""]
            for (title, items) in [
                ("Decisiones", brief.decisions),
                ("Tareas", brief.actions),
                ("Para mí", brief.personal),
            ] {
                lines.append("## \(title)")
                lines += items.map { item in
                    let stamp = passages.first(where: { $0.id == item.passage }).map { " [\(clockText($0.start))]" } ?? ""
                    return "- \(item.detail)\(stamp)"
                }
                if items.isEmpty { lines.append("Sin hallazgos.") }
                lines.append("")
            }
        }

        for (title, text) in [
            ("Transcripción original", { $0.original }),
            ("Transcripción en español", { $0.spanish }),
            ("Transcript in English", { $0.english }),
        ] as [(String, (Passage) -> String?)] {
            let rendered = passages.compactMap { passage -> String? in
                guard let value = text(passage) else { return nil }
                return "**\(clockText(passage.start)) · \(speakerName(passage.speaker))**  \n\(value)"
            }
            guard !rendered.isEmpty else { continue }
            lines += ["## \(title)", "", rendered.joined(separator: "\n\n"), ""]
        }
        return lines.joined(separator: "\n")
    }
}

func clockText(_ seconds: Double) -> String {
    let whole = Int(max(0, seconds))
    let minutes = whole / 60
    return String(format: "%02d:%02d", minutes, whole % 60)
}

enum ActaError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): message
        }
    }
}

struct Archive {
    let root: URL

    static func local() throws -> Self {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let folder = support.appending(path: "Acta", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return Self(root: folder)
    }

    func load() throws -> [Meeting] {
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        return urls.compactMap { folder in
            let info = folder.appending(path: "meeting.json")
            guard let data = try? Data(contentsOf: info) else { return nil }
            return try? JSONDecoder().decode(Meeting.self, from: data)
        }
        .sorted { $0.date > $1.date }
    }

    func save(_ meeting: Meeting) throws {
        let folder = root.appending(path: meeting.id.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(meeting).write(to: folder.appending(path: "meeting.json"), options: .atomic)
    }

    func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at: root.appending(path: id.uuidString))
    }

    func audio(for id: UUID) -> URL {
        root.appending(path: id.uuidString).appending(path: "meeting.wav")
    }
}

enum Keychain {
    private static let service = "app.actanotes.mac"

    static func read(_ account: String) throws -> String {
        var query = item(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        try check(status)
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    static func save(_ value: String, account: String) throws {
        let query = item(account)
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }

        let attributes = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            try check(SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    private static func item(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw ActaError.message("No se pudo acceder al Llavero de macOS (\(status)).")
        }
    }
}
