import AVFoundation
import CoreAudio
import Foundation
import Synchronization
import Testing
@testable import Acta

@Test func unfinishedWAVCanBeRecoveredAndSeparated() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let stereo = folder.appending(path: "meeting.wav")
    let samples = [Int16(1000), 0, -1000, 0]
    let pcm = samples.withUnsafeBytes { Data($0) }
    try (WAV.header(bytes: 0, channels: 2) + pcm + Data([0])).write(to: stereo)

    #expect(try WAV.repair(stereo) == 2)
    let file = try AVAudioFile(forReading: stereo)
    #expect(file.length == 2)
    #expect(file.fileFormat.channelCount == 2)
    #expect(file.fileFormat.sampleRate == 24_000)
    let tracks = WAV.monoTracks(pcm)
    #expect(tracks[1] == nil)
    let mic = try #require(tracks[0])
    let expected = [Int16(1000), -1000].withUnsafeBytes { Data($0) }
    #expect(Data(mic.dropFirst(WAV.headerSize)) == expected)
}

@Test func archiveAndMarkdownPreservePassagesAndCitations() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = Archive(root: root)
    let meeting = Meeting(
        title: "Planificación", mode: .online, language: .es, profile: Profile(name: "Ana"), transcriptionProvider: .whisper,
        passages: [Passage(id: 1, start: 65, speaker: "Voz 1", original: "Yes, Ana.",
                           spanish: "Sí, Ana.", english: "Yes, Ana.")],
        speakerNames: ["Voz 1": "Lucas"],
        brief: Brief(summary: "Se confirmó el plan.", decisions: [], actions: [],
                     personal: [Citation(detail: "Se mencionó a Ana.", passage: 1)])
    )
    try archive.save(meeting)
    let restored = try #require(archive.load().first)
    #expect(restored.id == meeting.id)
    #expect(restored.markdown.contains("Se mencionó a Ana. [01:05]"))
    #expect(restored.markdown.contains("01:05 · Lucas"))
    #expect(restored.markdown.contains("## Transcripción en español\n\n**01:05 · Lucas**  \nSí, Ana."))
    #expect(restored.markdown.contains("## Transcript in English\n\n**01:05 · Lucas**  \nYes, Ana."))
}

@Test func translationRejectsMissingPassages() async {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubResponses.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let ai = MeetingAI(credentials: Credentials(openAI: "stub", installation: "stub"), session: session)
    let passage = Passage(id: 1, start: 0, speaker: "Voz 1", original: "Hello.")
    await #expect(throws: ActaError.self) {
        try await ai.translate([passage])
    }
}

private final class StubResponses: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path == "/v1/responses"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let payload = #"""
        {"status":"completed","output":[{"content":[{"type":"output_text","text":"{\"translations\":[]}"}]}]}
        """#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Test func audioWriterConvertsAndKeepsBothSourcesOnTheSameTimeline() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: file) }
    let writer = try AudioWriter(url: file, onAudio: { _, _, _ in }, onFailure: { _ in })

    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let microphone = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
    let system = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
    microphone.frameLength = 4_800
    system.frameLength = 4_800
    let micSamples = try #require(microphone.floatChannelData?[0])
    let systemSamples = try #require(system.floatChannelData?[0])
    for frame in 0..<4_800 {
        micSamples[frame] = 0.1
        systemSamples[frame] = -0.2
    }
    let timestamp = CMClockGetTime(CMClockGetHostTimeClock()).seconds

    writer.queue.sync {
        writer.accept(microphone, at: timestamp, track: .microphone)
        writer.accept(system, at: timestamp, track: .system)
    }
    let frames = try writer.finish()
    #expect(frames > 4_600)
    let wav = try Data(contentsOf: file)
    let midpoint = WAV.headerSize + WAV.sampleRate / 7 * 4
    wav.withUnsafeBytes {
        #expect($0.loadUnaligned(fromByteOffset: midpoint, as: Int16.self) > 2_000)
        #expect($0.loadUnaligned(fromByteOffset: midpoint + 2, as: Int16.self) < -4_000)
    }
}

@Test(arguments: [TextProvider.deepseek, .claude, .custom])
func routesTextToTheSelectedProviderWithoutAnOpenAIKey(_ provider: TextProvider) async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ProviderStub.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    var settings = ProviderSettings(audio: .whisper, text: provider)
    settings.customURL = "https://custom.example/v1/"
    settings.models[.custom] = "local-model"
    let keys = ProviderKeys(deepseek: "deepseek-key", claude: "claude-key")
    let credentials = Credentials(openAI: keys.openAI, installation: "installation",
                                  audioProvider: .whisper, textService: try settings.textService(keys: keys))
    let ai = MeetingAI(credentials: credentials, session: session)
    let caption = LiveCaption(id: 1, start: 0, text: "Hello.")
    let translations = try await ai.translateCaptions([caption], into: .es)
    #expect(translations.map(\.id) == [1])
    #expect(translations.map(\.text) == ["Hola."])
    await #expect(throws: ActaError.self) {
        try await ai.translateCaptions([caption, LiveCaption(id: 2, start: 1, text: "Goodbye.")], into: .es)
    }
}

@Test func customURLUsesChatCompletionsAndAllowsOnlyLocalHTTP() throws {
    #expect(try ProviderSettings.customEndpoint("http://localhost:11434/v1/").absoluteString ==
            "http://localhost:11434/v1/chat/completions")
    #expect(try ProviderSettings.customEndpoint("https://example.com/api/chat/completions").path ==
            "/api/chat/completions")
    #expect(throws: ActaError.self) { try ProviderSettings.customEndpoint("http://example.com/v1") }
    #expect(throws: ActaError.self) { try ProviderSettings.customEndpoint("https://example.com/v1?key=hidden") }
}

private final class ProviderStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        let payload: String
        let valid: Bool
        switch url.host {
        case "api.deepseek.com":
            valid = url.path == "/chat/completions" && authorization == "Bearer deepseek-key"
            payload = #"""
                {"choices":[{"finish_reason":"stop","message":{"content":"{\"translations\":[{\"id\":1,\"text\":\"Hola.\"}]}"}}]}
                """#
        case "api.anthropic.com":
            valid = url.path == "/v1/messages" && authorization == nil &&
                    request.value(forHTTPHeaderField: "x-api-key") == "claude-key"
            payload = #"""
                {"stop_reason":"end_turn","content":[{"type":"thinking"},{"type":"text","text":"{\"translations\":[{\"id\":1,\"text\":\"Hola.\"}]}"}]}
                """#
        case "custom.example":
            valid = url.path == "/v1/chat/completions" && authorization == nil
            payload = #"{"choices":[{"finish_reason":"stop","message":{"content":"```json\n{\"translations\":[{\"id\":1,\"text\":\"Hola.\"}]}\n```"}}]}"#
        default:
            valid = false
            payload = ""
        }

        let response = HTTPURLResponse(url: url, statusCode: valid ? 200 : 400, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Test func legacyAudioSettingMigratesToLocalWhisper() throws {
    let oldSettings = Data(#"{"audio":"deepgram","text":"claude","deepgramVoices":true,"models":["claude","claude-test-model"],"customURL":""}"#.utf8)
    let settings = try JSONDecoder().decode(ProviderSettings.self, from: oldSettings)
    #expect(settings.audio == .whisper)
    #expect(settings.text == .claude)
    #expect(settings.model(for: .claude) == "claude-test-model")
}

@Test func whisperConvertsMillisecondOffsetsToSeconds() throws {
    let json = #"{"transcription":[{"offsets":{"from":1200,"to":3200},"text":" Hola. "},{"offsets":{"from":3200},"text":" "}]}"#
    let segments = try Whisper.segments(from: Data(json.utf8))
    #expect(segments == [SpeechSegment(offset: 1.2, text: "Hola.")])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["ACTA_WHISPER_TEST_APP"] != nil &&
                   ProcessInfo.processInfo.environment["ACTA_WHISPER_TEST_WAV"] != nil))
func packagedWhisperTranscribesAudioLocally() async throws {
    let environment = ProcessInfo.processInfo.environment
    let app = try #require(environment["ACTA_WHISPER_TEST_APP"])
    let bundle = try #require(Bundle(url: URL(fileURLWithPath: app)))
    let wav = try #require(environment["ACTA_WHISPER_TEST_WAV"])
    let whisper = try Whisper.local(in: bundle)
    let segments = try await whisper.transcribe(Data(contentsOf: URL(fileURLWithPath: wav)))
    #expect(segments.contains { $0.text.localizedCaseInsensitiveContains("country") })
}

@Test @MainActor func microphoneTapWritesFromAnAudioQueue() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: file) }
    let writer = try AudioWriter(url: file, onAudio: { _, _, _ in }, onFailure: { _ in })
    let tap = writer.microphoneTap()

    _ = try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
        DispatchQueue(label: "test.acta.microphone-callback").async {
            do {
                #expect(!Thread.isMainThread)
                let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
                buffer.frameLength = 4_800
                let samples = try #require(buffer.floatChannelData?[0])
                samples.initialize(repeating: 0.15, count: 4_800)
                let time = AVAudioTime(hostTime: CMClockConvertHostTimeToSystemUnits(CMClockGetTime(CMClockGetHostTimeClock())))
                tap(buffer, time)
                completion.resume()
            } catch {
                completion.resume(throwing: error)
            }
        }
    }

    let frames = try writer.finish()
    #expect(frames > 4_600)
    let wav = try Data(contentsOf: file)
    let channelOffset = WAV.headerSize + WAV.sampleRate / 7 * 4
    #expect(wav.count >= channelOffset + 4)
    guard wav.count >= channelOffset + 4 else { return }
    wav.withUnsafeBytes {
        #expect($0.loadUnaligned(fromByteOffset: channelOffset, as: Int16.self) > 2_000)
        #expect($0.loadUnaligned(fromByteOffset: channelOffset + 2, as: Int16.self) == 0)
    }
}

@Test func liveAudioFlushesAtPauseOrAtTheMaximumAndKeepsTheTail() throws {
    let samplesPerBlock = WAV.sampleRate / 5
    let speech = [Int16](repeating: 500, count: samplesPerBlock).withUnsafeBytes { Data($0) }
    let silence = Data(repeating: 0, count: speech.count)
    var windows = LiveAudioWindows()

    for _ in 0..<4 { #expect(windows.append(speech) == nil) }
    #expect(windows.append(silence) == nil)
    let paused = windows.append(silence)
    let naturalWindow = try #require(paused)
    #expect(naturalWindow == speech + speech + speech + speech + silence + silence)

    for _ in 0..<15 { #expect(windows.append(speech) == nil) }
    #expect(windows.append(speech)?.count == speech.count * 16)
    #expect(windows.append(speech) == nil)
    #expect(windows.finish() == speech)
    #expect(windows.finish() == nil)
}

@Test func liveTranslationBatchesRecentCaptionsInOrderDuringBacklog() async {
    let pending = PendingLiveCaptions()
    let caption = LiveCaption(id: 0, start: 0, text: "Primero")
    #expect(await pending.append(caption) == nil)
    #expect(await pending.takeBatch() == [caption])
    for id in 1...4 {
        #expect(await pending.append(LiveCaption(id: id, start: Double(id), text: "Fragmento")) == nil)
    }
    #expect(await pending.append(LiveCaption(id: 5, start: 5, text: "Último")) == 1)
    #expect(await pending.takeBatch().map(\.id) == [2, 3, 4, 5])
    #expect(await pending.takeBatch().isEmpty)
}

@Test func streamedCaptionsPreserveSplitWordsAndBreakAtPauses() {
    var stream = StreamingCaptions()
    stream.append("Buenos días a to", at: 1)
    stream.append("dos los presentes.", at: 1.2)
    stream.append(" Vamos a hablar del proyecto", at: 1.4)
    stream.append(" Atlas", at: 1.6)
    stream.append(" Ahora revisemos el plan.", at: 4)
    stream.append("\nSiguiente punto", at: 5)
    #expect(stream.captions.map(\.text) == [
        "Buenos días a todos los presentes.", "Vamos a hablar del proyecto Atlas",
        "Ahora revisemos el plan.", "Siguiente punto",
    ])
    #expect(stream.captions.map(\.start) == [1, 1.4, 4, 5])
}

@Test func coreAudioTapRecordsAndDetectsTheSystemChannel() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: file) }
    let detected = Mutex(false)
    let writer = try AudioWriter(url: file, onAudio: { _, _, signal in
        if signal { detected.withLock { $0 = true } }
    }, onFailure: { _ in })
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let callback = writer.playbackTap(format: format)

    writer.queue.sync {
        let input = AudioBufferList.allocate(maximumBuffers: 2)
        defer { input.unsafeMutablePointer.deallocate() }
        var hardware = [Float](repeating: -0.15, count: 4_800)
        var playback = [Float](repeating: 0.25, count: 4_800)
        hardware.withUnsafeMutableBytes { hardwareBytes in
            playback.withUnsafeMutableBytes { playbackBytes in
                input[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(hardwareBytes.count), mData: hardwareBytes.baseAddress)
                input[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(playbackBytes.count), mData: playbackBytes.baseAddress)
                var time = AudioTimeStamp()
                time.mHostTime = CMClockConvertHostTimeToSystemUnits(CMClockGetTime(CMClockGetHostTimeClock()))
                time.mFlags = .hostTimeValid
                var output = AudioBufferList()
                withUnsafePointer(to: time) {
                    callback($0, input.unsafePointer, $0, &output, $0)
                }
            }
        }
    }

    #expect(try writer.finish() > 4_600)
    #expect(detected.withLock { $0 })
    let wav = try Data(contentsOf: file)
    let offset = WAV.headerSize + WAV.sampleRate / 7 * 4
    try #require(wav.count >= offset + 4)
    wav.withUnsafeBytes {
        #expect($0.loadUnaligned(fromByteOffset: offset, as: Int16.self) == 0)
        #expect($0.loadUnaligned(fromByteOffset: offset + 2, as: Int16.self) > 6_000)
    }
}

@Test func meetingTitleAndExportIncludeTheStartTimeInTheRecordedTimeZone() throws {
    let start = try #require(ISO8601DateFormatter().date(from: "2026-12-13T21:25:00Z"))
    let meeting = Meeting(title: "Planificación semanal", date: start, mode: .online, language: .es,
                          profile: Profile(), startTimeZoneID: "America/La_Paz")
    #expect(meeting.displayTitle == "Planificación semanal · 13/12/2026 17:25")
    #expect(meeting.markdown.hasPrefix("# Planificación semanal · 13/12/2026 17:25\n"))
    #expect(meeting.markdownFilename == "Planificación semanal · 13-12-2026 17-25.md")

    let legacyDate = start.formatted(date: .abbreviated, time: .shortened)
    let legacy = Meeting(title: "Reunión del \(legacyDate)", date: start, mode: .microphone,
                         language: .es, profile: Profile())
    #expect(legacy.name == "Reunión")
    #expect(legacy.displayTitle == "Reunión · \(legacy.startStamp)")
}
