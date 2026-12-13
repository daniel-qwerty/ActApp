import Foundation
import Observation

@MainActor
@Observable
final class Workspace {
    enum Phase: Equatable {
        case idle, starting, recording, finishing, processing(String)
    }

    var meetings: [Meeting] = []
    var selectedID: UUID?
    var phase: Phase = .idle
    var title = ""
    var mode: CaptureMode = .microphone
    var language: LiveLanguage = .es
    var profile = Profile()
    var consent = false
    private(set) var providers = ProviderSettings()
    private(set) var recordingSetupIssue: String? = "Configura los proveedores para empezar."
    var canRecord: Bool { recordingSetupIssue == nil }
    private(set) var liveCaptions: [LiveCaptionPair] = []
    private(set) var liveCaptionRevision = 0
    private(set) var streamingOriginal = StreamingCaptions()
    private(set) var streamingTranslation = StreamingCaptions()
    private(set) var activeAudioProvider: AudioProvider = .whisper
    var level = 0.0
    private(set) var receivedSystemAudio = false
    var liveStatus = "Conectando…"
    var error: String?
    var showsSettings = false
    var startedAt: Date?
    private(set) var activeLanguage: LiveLanguage = .es

    private let archive: Archive?
    private let defaults = UserDefaults.standard
    private let installation: String
    private var capture: AudioCapture?
    private var audioStream: AsyncStream<Data>.Continuation?
    private var live: LiveTranslation?
    private var liveTask: Task<Void, Never>?
    private var recordingCredentials: Credentials?
    private var activeID: UUID?
    private var captureFailure: String?

    init() {
        if ProcessInfo.processInfo.arguments.contains("--demo") {
            installation = ""
            archive = nil
            showExample()
            return
        }
        archive = try? Archive.local()
        installation = defaults.string(forKey: "installation") ?? UUID().uuidString
        defaults.set(installation, forKey: "installation")
        profile.name = defaults.string(forKey: "name") ?? ""
        profile.context = defaults.string(forKey: "context") ?? ""
        mode = CaptureMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .microphone
        language = LiveLanguage(rawValue: defaults.string(forKey: "language") ?? "") ?? .es
        do {
            guard let archive else { throw ActaError.message("No se pudo abrir la carpeta local de Acta.") }
            meetings = try archive.load()
            if let data = defaults.data(forKey: "providers") {
                providers = try JSONDecoder().decode(ProviderSettings.self, from: data)
            }
            updateAvailability(try keys())
        } catch {
            self.error = error.localizedDescription
        }
    }

    var selected: Meeting? {
        meetings.first { $0.id == selectedID }
    }

    var floatingTranslations: [LiveCaption] {
        if activeAudioProvider == .openAI {
            return Array(streamingTranslation.captions.suffix(2))
        }
        let recent = liveCaptions.reversed().lazy.compactMap { pair -> LiveCaption? in
            guard case .ready(let text) = pair.translation else { return nil }
            return LiveCaption(id: pair.id, start: pair.original.start, text: text)
        }.prefix(2)
        return Array(recent.reversed())
    }

    func showExample() {
        guard phase == .idle else { return }
        let sample = Example.meeting
        if !meetings.contains(where: { $0.id == sample.id }) { meetings.insert(sample, at: 0) }
        selectedID = sample.id
    }

    func hasAudio(_ meeting: Meeting) -> Bool {
        guard !meeting.isExample, let url = archive?.audio(for: meeting.id),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
        return size > WAV.headerSize
    }

    var textDestination: String {
        providers.text == .custom
            ? (try? ProviderSettings.customEndpoint(providers.customURL).host) ?? providers.text.name
            : providers.text.name
    }

    var dataFlow: String {
        switch providers.audio {
        case .whisper: "Whisper transcribe en este Mac. Acta envía el texto a \(textDestination)."
        case .openAI: "Acta envía el audio a OpenAI y el texto a \(textDestination)."
        }
    }

    func retryDestination(for meeting: Meeting) -> String {
        if meeting.passages.isEmpty { return dataFlow }
        return "Procesar el acta con \(textDestination)"
    }

    func keys() throws -> ProviderKeys {
        try ProviderKeys(openAI: Keychain.read("openai"),
                         deepseek: Keychain.read("deepseek"), claude: Keychain.read("claude"), custom: Keychain.read("custom"))
    }

    func saveSettings(profile: Profile, providers: ProviderSettings, keys: ProviderKeys) throws {
        if providers.text == .custom {
            _ = try providers.textService(keys: keys)
        }
        let data = try JSONEncoder().encode(providers)
        let previous = try self.keys()
        let values = [
            ("openai", keys.openAI, previous.openAI),
            ("deepseek", keys.deepseek, previous.deepseek), ("claude", keys.claude, previous.claude),
            ("custom", keys.custom, previous.custom),
        ]
        do {
            for (account, value, old) in values where value.trimmed != old {
                try Keychain.save(value.trimmed, account: account)
            }
        } catch {
            if let actual = try? self.keys() { updateAvailability(actual) }
            throw error
        }
        self.profile = profile
        self.providers = providers
        consent = false
        defaults.set(profile.name, forKey: "name")
        defaults.set(profile.context, forKey: "context")
        defaults.set(data, forKey: "providers")
        updateAvailability(try self.keys())
    }

    private func updateAvailability(_ keys: ProviderKeys) {
        do {
            try providers.validateAudio(keys: keys)
            _ = try providers.textService(keys: keys)
            recordingSetupIssue = nil
        } catch {
            recordingSetupIssue = error.localizedDescription
        }
    }

    func start() async {
        guard phase == .idle else { return }
        guard canRecord else { showsSettings = true; return }
        guard consent else { return }
        guard let archive else {
            error = "No se pudo abrir la carpeta local de Acta."
            return
        }
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var meeting = Meeting(
            title: cleanedTitle.isEmpty ? "Reunión" : cleanedTitle,
            mode: mode, language: language, profile: profile, transcriptionProvider: providers.audio,
            startTimeZoneID: TimeZone.current.identifier
        )

        phase = .starting
        activeID = meeting.id
        captureFailure = nil
        liveCaptions = []
        liveCaptionRevision = 0
        streamingOriginal = StreamingCaptions()
        streamingTranslation = StreamingCaptions()
        level = 0
        receivedSystemAudio = false
        liveStatus = "Conectando…"
        activeLanguage = language
        defaults.set(mode.rawValue, forKey: "mode")
        defaults.set(language.rawValue, forKey: "language")

        do {
            let credentials = try credentials(forRecording: true)
            try store(meeting)
            selectedID = meeting.id
            let (audio, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingOldest(100))
            audioStream = continuation
            let onFailure: @Sendable (String) -> Void = { [weak self, id = meeting.id] message in
                Task { @MainActor in
                    guard let self, self.activeID == id else { return }
                    self.captureFailure = message
                    if self.phase == .recording { await self.stop() }
                }
            }
            let capture = try AudioCapture(url: archive.audio(for: meeting.id), mode: meeting.mode, onAudio: { [weak self, id = meeting.id] data, level, systemSignal in
                let result = continuation.yield(data)
                if case .dropped = result { continuation.finish() }
                Task { @MainActor in
                    guard let self, self.activeID == id else { return }
                    self.level = level
                    if systemSignal { self.receivedSystemAudio = true }
                    if case .dropped = result {
                        self.stopLive()
                        self.liveStatus = "Sin conexión · audio guardado"
                    }
                }
            }, onFailure: onFailure)
            self.capture = capture
            try await capture.start(onFailure: onFailure)
            if let captureFailure { throw ActaError.message(captureFailure) }
            meeting.date = .now
            meeting.startTimeZoneID = TimeZone.current.identifier
            try store(meeting)
            startedAt = meeting.date
            recordingCredentials = credentials
            activeAudioProvider = credentials.audioProvider
            phase = .recording
            consent = false
            title = ""
            let live = LiveTranslation(credentials: credentials, language: language)
            self.live = live
            liveTask = Task { [weak self] in
                do {
                    try await live.run(audio: audio) { [weak self, id = meeting.id] event in
                        await self?.accept(event, meetingID: id)
                    }
                    if self?.phase == .recording, self?.activeID == meeting.id {
                        self?.liveStatus = "Sesión de subtítulos terminada · audio guardado"
                    }
                } catch {
                    guard let self, self.activeID == meeting.id, !Task.isCancelled else { return }
                    self.liveStatus = "Subtítulos desconectados · audio guardado"
                    continuation.finish()
                }
            }
        } catch {
            _ = try? await capture?.stop()
            capture = nil
            stopLive()
            activeID = nil
            phase = .idle
            if !hasAudio(meeting) {
                try? archive.remove(meeting.id)
                meetings.removeAll { $0.id == meeting.id }
                selectedID = nil
            }
            self.error = error.localizedDescription
        }
    }

    func stop() async {
        guard phase == .recording, let capture, let activeID,
              let meeting = meetings.first(where: { $0.id == activeID }),
              let credentials = recordingCredentials else { return }
        phase = .finishing
        var captureProblem = captureFailure
        do {
            let frames = try await capture.stop()
            if frames == 0 { captureProblem = "No se recibió audio. Revisa la entrada seleccionada en Ajustes del Sistema." }
        } catch {
            captureProblem = error.localizedDescription
        }
        self.capture = nil
        recordingCredentials = nil

        audioStream?.finish()
        if credentials.audioProvider == .whisper {
            liveTask?.cancel()
        } else if let live, let liveTask {
            Task {
                try? await Task.sleep(for: .seconds(12))
                live.close()
                liveTask.cancel()
            }
        }
        // The final transcript comes from the local tracks, including audio captured after a network failure.
        self.live = nil
        self.liveTask = nil
        self.audioStream = nil
        self.activeID = nil
        if let captureProblem { self.error = captureProblem }
        guard hasAudio(meeting) else { phase = .idle; return }

        await process(meeting, using: credentials)
    }

    func retry() async {
        guard phase == .idle, let meeting = selected, hasAudio(meeting), !meeting.isComplete else { return }
        do {
            await process(meeting, using: try credentials())
        } catch {
            self.error = error.localizedDescription
        }
    }

    func renameSpeaker(_ key: String, to name: String) {
        guard phase == .idle, var meeting = selected else { return }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        meeting.speakerNames[key] = cleaned.isEmpty ? nil : cleaned
        do {
            try store(meeting)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func removeSelected() {
        guard phase == .idle, let meeting = selected else { return }
        do {
            if !meeting.isExample { try archive?.remove(meeting.id) }
            meetings.removeAll { $0.id == meeting.id }
            selectedID = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func process(_ original: Meeting, using credentials: Credentials) async {
        guard let archive else { phase = .idle; return }
        let ai = MeetingAI(credentials: credentials)
        var meeting = original
        phase = .processing("Preparando la transcripción…")
        defer { phase = .idle }

        do {
            let url = archive.audio(for: meeting.id)
            let totalFrames = try WAV.repair(url)
            guard totalFrames > 0 else { throw ActaError.message("La grabación no contiene audio.") }
            if meeting.processedFrames < totalFrames {
                switch credentials.audioProvider {
                case .whisper:
                    guard credentials.whisper != nil else {
                        throw ActaError.message("El motor local de Whisper no está disponible. Vuelve a abrir la app con el modelo incluido.")
                    }
                case .openAI:
                    guard !credentials.openAI.isEmpty else {
                        throw ActaError.message("Añade la clave de OpenAI o elige Whisper local para transcribir.")
                    }
                }
                if (meeting.transcriptionProvider ?? .openAI) != credentials.audioProvider {
                    meeting.processedFrames = 0
                    meeting.passages = []
                    meeting.speakerNames = [:]
                }
                meeting.transcriptionProvider = credentials.audioProvider
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                try file.seek(toOffset: UInt64(WAV.headerSize + meeting.processedFrames * 4))
                let names = [meeting.profile.name, meeting.profile.context].joined(separator: " ")
                let windowSeconds = credentials.audioProvider == .whisper ? 25 : 45

                while meeting.processedFrames < totalFrames {
                    let progress = meeting.processedFrames * 100 / totalFrames
                    phase = .processing("Transcribiendo con \(credentials.audioProvider.name) · \(progress) %")
                    let frames = min(WAV.sampleRate * windowSeconds, totalFrames - meeting.processedFrames)
                    guard let bytes = try file.read(upToCount: frames * 4), bytes.count == frames * 4 else {
                        throw ActaError.message("No se pudo leer el siguiente tramo de audio.")
                    }
                    let mono = WAV.monoTracks(bytes)
                    let tracks: [[SpeechSegment]]
                    if let whisper = credentials.whisper {
                        tracks = try await [transcribe(mono[0], with: whisper), transcribe(mono[1], with: whisper)]
                    } else {
                        async let microphone = transcribe(mono[0], using: ai, names: names)
                        async let system = transcribe(mono[1], using: ai, names: names)
                        tracks = try await [microphone, system]
                    }
                    let timed = tracks.enumerated().flatMap { index, track in
                        track.map { (source: index == 0 ? "Micrófono" : "Audio del Mac", segment: $0) }
                    }.sorted { $0.segment.offset < $1.segment.offset }
                    for (speaker, segment) in timed {
                        meeting.passages.append(Passage(
                            id: meeting.passages.count + 1,
                            start: Double(meeting.processedFrames) / Double(WAV.sampleRate) + segment.offset,
                            speaker: speaker, original: segment.text
                        ))
                    }
                    meeting.processedFrames += frames
                    try store(meeting)
                }
            }

            guard !meeting.passages.isEmpty else {
                throw ActaError.message("No se detectó conversación en la grabación.")
            }

            let source = credentials.textService?.identity
            if meeting.translationService != source {
                for index in meeting.passages.indices {
                    meeting.passages[index].spanish = nil
                    meeting.passages[index].english = nil
                }
                meeting.translationService = source
                try store(meeting)
            }

            let untranslated = meeting.passages.indices.filter {
                meeting.passages[$0].spanish == nil || meeting.passages[$0].english == nil
            }
            for start in stride(from: 0, to: untranslated.count, by: 20) {
                phase = .processing("Traduciendo al español y al inglés…")
                let indices = untranslated.dropFirst(start).prefix(20)
                let batch = try await ai.translate(indices.map { meeting.passages[$0] })
                let translations = Dictionary(uniqueKeysWithValues: batch.map { ($0.id, $0) })
                for index in indices {
                    let translation = translations[meeting.passages[index].id]
                    meeting.passages[index].spanish = translation?.spanish
                    meeting.passages[index].english = translation?.english
                }
                try store(meeting)
            }
            phase = .processing("Preparando el resumen y tus pendientes…")
            meeting.brief = try await ai.summarize(meeting)
            try store(meeting)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func transcribe(_ data: Data?, using ai: MeetingAI, names: String) async throws -> [SpeechSegment] {
        guard let data else { return [] }
        let text = try await ai.transcribe(data, names: names)
        return text.isEmpty ? [] : [SpeechSegment(offset: 0, text: text)]
    }

    private func transcribe(_ data: Data?, with whisper: Whisper) async throws -> [SpeechSegment] {
        guard let data else { return [] }
        return try await whisper.transcribe(data)
    }

    private func credentials(forRecording: Bool = false) throws -> Credentials {
        let keys = try keys()
        if forRecording { try providers.validateAudio(keys: keys) }
        let whisper = providers.audio == .whisper ? try? Whisper.local() : nil
        return Credentials(openAI: keys.openAI, installation: installation,
                           audioProvider: providers.audio, textService: try providers.textService(keys: keys),
                           whisper: whisper)
    }

    private func store(_ meeting: Meeting) throws {
        if !meeting.isExample { try archive?.save(meeting) }
        if let index = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[index] = meeting
        } else {
            meetings.insert(meeting, at: 0)
        }
    }

    private func stopLive() {
        audioStream?.finish()
        live?.close()
        liveTask?.cancel()
        audioStream = nil
        live = nil
        liveTask = nil
    }

    private func accept(_ event: LiveTranslation.Event, meetingID: UUID) {
        guard meetingID == activeID else { return }
        switch event {
        case .ready: liveStatus = "Subtítulos en vivo"
        case .fragment(let caption):
            liveCaptions.append(LiveCaptionPair(original: caption))
            liveCaptionRevision += 1
        case .translations(let translations):
            for translation in translations {
                setLiveTranslation(.ready(translation.text.trimmed), for: translation.id)
            }
            liveStatus = "Subtítulos en vivo"
        case .untranslated(let ids):
            for id in ids { setLiveTranslation(.unavailable, for: id) }
        case .originalDelta(let delta, let elapsed):
            streamingOriginal.append(delta, at: elapsed ?? Date.now.timeIntervalSince(startedAt ?? .now))
        case .translatedDelta(let delta, let elapsed):
            streamingTranslation.append(delta, at: elapsed ?? Date.now.timeIntervalSince(startedAt ?? .now))
            liveStatus = "Subtítulos en vivo"
        case .warning(let message): liveStatus = message
        }
    }

    private func setLiveTranslation(_ translation: LiveCaptionPair.Translation, for id: Int) {
        guard let index = liveCaptions.lastIndex(where: { $0.id == id }) else { return }
        liveCaptions[index].translation = translation
        liveCaptionRevision += 1
    }
}

private enum Example {
    static let meeting = Meeting(
        id: UUID(uuidString: "79B22C35-2BEC-4CD5-9311-842ACF9B3FA6")!,
        title: "Lanzamiento de Atlas", date: Date(timeIntervalSince1970: 1_787_237_400),
        mode: .online, language: .es, profile: Profile(name: "Alex", context: "Integración de Atlas"),
        isExample: true,
        passages: [
            Passage(id: 1, start: 2, speaker: "Marina", original: "La prueba piloto empieza el jueves con tres clientes.",
                    spanish: "La prueba piloto empieza el jueves con tres clientes.",
                    english: "The pilot starts on Thursday with three clients."),
            Passage(id: 2, start: 8, speaker: "Jordan", original: "Alex, could you verify the Atlas integration before Wednesday at noon?",
                    spanish: "Alex, ¿podrías verificar la integración de Atlas antes del miércoles al mediodía?",
                    english: "Alex, could you verify the Atlas integration before Wednesday at noon?"),
            Passage(id: 3, start: 15, speaker: "Alex", original: "Sí, y voy a publicar el resultado en el canal del proyecto.",
                    spanish: "Sí, y voy a publicar el resultado en el canal del proyecto.",
                    english: "Yes, and I'll post the result in the project channel."),
        ],
        brief: Brief(
            summary: "El equipo aprobó una prueba piloto de Atlas con tres clientes. Alex validará la integración y compartirá el resultado antes del piloto.",
            decisions: [Citation(detail: "Iniciar el piloto el jueves con tres clientes.", passage: 1)],
            actions: [Citation(detail: "Alex verificará la integración antes del miércoles al mediodía.", passage: 2)],
            personal: [Citation(detail: "Jordan te pidió verificar la integración de Atlas.", passage: 2),
                       Citation(detail: "Te comprometiste a publicar el resultado en el canal del proyecto.", passage: 3)]
        )
    )
}
