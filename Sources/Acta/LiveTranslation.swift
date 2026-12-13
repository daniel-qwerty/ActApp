import Foundation

final class LiveTranslation: Sendable {
    enum Event: Sendable {
        case ready
        case fragment(LiveCaption)
        case translations([MeetingAI.CaptionTranslation])
        case untranslated([Int])
        case originalDelta(String, elapsed: Double?)
        case translatedDelta(String, elapsed: Double?)
        case warning(String)
    }

    private struct OpenAIEvent: Decodable {
        let type: String
        let delta: String?
        let elapsed_ms: Int?

        var elapsed: Double? { elapsed_ms.map { Double($0) / 1_000 } }
    }

    private let socket: URLSessionWebSocketTask?
    private let language: LiveLanguage
    private let credentials: Credentials

    init(credentials: Credentials, language: LiveLanguage) {
        self.credentials = credentials
        self.language = language
        if credentials.audioProvider == .openAI {
            var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/realtime/translations?model=gpt-realtime-translate")!)
            request.setValue("Bearer \(credentials.openAI)", forHTTPHeaderField: "Authorization")
            request.setValue(credentials.installation, forHTTPHeaderField: "OpenAI-Safety-Identifier")
            socket = URLSession.shared.webSocketTask(with: request)
        } else {
            socket = nil
        }
    }

    func run(audio: AsyncStream<Data>, onEvent: @Sendable @escaping (Event) async -> Void) async throws {
        if let socket {
            socket.resume()
            defer { close() }
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await self.sendAudio(audio, to: socket) }
                group.addTask { try await self.receiveOpenAI(from: socket, onEvent: onEvent) }
                do {
                    while try await group.next() != nil {}
                } catch {
                    close()
                    group.cancelAll()
                    throw error
                }
            }
            return
        }
        guard let whisper = credentials.whisper else {
            throw ActaError.message("Whisper local no está disponible.")
        }
        try await runWhisper(whisper, audio: audio, onEvent: onEvent)
    }

    private func runWhisper(
        _ whisper: Whisper, audio: AsyncStream<Data>, onEvent: @Sendable @escaping (Event) async -> Void
    ) async throws {
        await onEvent(.ready)
        let pending = PendingLiveCaptions()
        // Two workers keep one slow text request from blocking the next fragment.
        let notifications = (0..<2).map { _ in
            AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        }
        let wake = notifications.map(\.continuation)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                defer { for notification in wake { notification.finish() } }
                var windows = LiveAudioWindows()
                var position = 0
                for await chunk in audio {
                    try Task.checkCancellation()
                    if let pcm = windows.append(chunk) {
                        try await self.transcribe(pcm, at: position, with: whisper, pending: pending, wake: wake, onEvent: onEvent)
                        position += pcm.count / 2
                    }
                }
                if let pcm = windows.finish() {
                    try await self.transcribe(pcm, at: position, with: whisper, pending: pending, wake: wake, onEvent: onEvent)
                }
            }
            for (updates, _) in notifications {
                group.addTask {
                    let ai = MeetingAI(credentials: self.credentials)
                    for await _ in updates {
                        var captions = await pending.takeBatch()
                        while !captions.isEmpty {
                            try Task.checkCancellation()
                            do {
                                let result = try await ai.translateCaptions(captions, into: self.language)
                                await onEvent(.translations(result))
                            } catch {
                                try Task.checkCancellation()
                                await onEvent(.untranslated(captions.map(\.id)))
                            }
                            captions = await pending.takeBatch()
                        }
                    }
                }
            }
            while try await group.next() != nil {}
        }
    }

    func close() {
        socket?.cancel(with: .normalClosure, reason: nil)
    }

    private func sendAudio(_ audio: AsyncStream<Data>, to socket: URLSessionWebSocketTask) async throws {
        try await send(["type": "session.update", "session": [
            "audio": [
                "input": ["transcription": ["model": "gpt-realtime-whisper"]],
                "output": ["language": language.rawValue],
            ],
        ]], to: socket)
        for await chunk in audio where !chunk.isEmpty {
            try Task.checkCancellation()
            try await send(["type": "session.input_audio_buffer.append", "audio": chunk.base64EncodedString()], to: socket)
        }
        try await send(["type": "session.close"], to: socket)
    }

    private func receiveOpenAI(from socket: URLSessionWebSocketTask, onEvent: @Sendable (Event) async -> Void) async throws {
        while !Task.isCancelled {
            let event = try JSONDecoder().decode(OpenAIEvent.self, from: await receive(from: socket))
            switch event.type {
            case "session.closed": return
            case "error": throw ActaError.message("OpenAI interrumpió los subtítulos en vivo.")
            case "session.updated": await onEvent(.ready)
            case "session.input_transcript.delta": await onEvent(.originalDelta(event.delta ?? "", elapsed: event.elapsed))
            case "session.output_transcript.delta": await onEvent(.translatedDelta(event.delta ?? "", elapsed: event.elapsed))
            default: continue
            }
        }
    }

    private func transcribe(
        _ pcm: Data, at position: Int, with whisper: Whisper, pending: PendingLiveCaptions,
        wake: [AsyncStream<Void>.Continuation], onEvent: @Sendable (Event) async -> Void
    ) async throws {
        let wav = WAV.header(bytes: pcm.count, channels: 1) + pcm
        let segments = try await whisper.transcribe(wav)
        guard let first = segments.first else { return }
        let start = Double(position) / Double(WAV.sampleRate) + first.offset
        let caption = LiveCaption(id: position, start: start, text: segments.map(\.text).joined(separator: " "))
        await onEvent(.fragment(caption))
        if let dropped = await pending.append(caption) {
            await onEvent(.untranslated([dropped]))
            await onEvent(.warning("La traducción en vivo se retrasó · audio guardado"))
        }
        for notification in wake { notification.yield(()) }
    }

    private func receive(from socket: URLSessionWebSocketTask) async throws -> Data {
        switch try await socket.receive() {
        case .string(let text): Data(text.utf8)
        case .data(let bytes): bytes
        @unknown default: throw ActaError.message("El proveedor de audio devolvió un mensaje desconocido.")
        }
    }

    private func send(_ event: [String: Any], to socket: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: event)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }
}
