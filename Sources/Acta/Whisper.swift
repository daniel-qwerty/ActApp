import Foundation

struct SpeechSegment: Equatable, Sendable {
    let offset: Double
    let text: String
}

struct Whisper: Sendable {
    let executable: URL
    let model: URL

    static func local(in bundle: Bundle = .main) throws -> Self {
        let bundled = bundle.url(forAuxiliaryExecutable: "whisper-cli")
        let candidates = [bundled, URL(fileURLWithPath: "/opt/homebrew/bin/whisper-cli"),
                          URL(fileURLWithPath: "/usr/local/bin/whisper-cli")]
        let files = FileManager.default
        guard let executable = candidates.compactMap({ $0 }).first(where: { files.isExecutableFile(atPath: $0.path) }) else {
            throw ActaError.message("Falta el motor de Whisper. Abre la versión de Acta con Whisper incluido.")
        }
        let bundledModel = bundle.url(forResource: "ggml-base-q5_1", withExtension: "bin")
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let localModel = support?.appending(path: "Acta/Models/ggml-base-q5_1.bin")
        guard let model = [bundledModel, localModel].compactMap({ $0 }).first(where: { files.isReadableFile(atPath: $0.path) }) else {
            throw ActaError.message("Falta el modelo multilingüe de Whisper. Abre la versión de Acta con el modelo incluido.")
        }
        return Self(executable: executable, model: model)
    }

    @concurrent
    func transcribe(_ wav: Data) async throws -> [SpeechSegment] {
        try Task.checkCancellation()
        guard Self.hasSignal(wav) else { return [] }

        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "Acta-Whisper-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }

        let audio = folder.appending(path: "audio.wav")
        let output = folder.appending(path: "transcript")
        try wav.write(to: audio)

        let process = Process()
        process.executableURL = executable
        process.arguments = ["-ng", "-m", model.path, "-f", audio.path, "-l", "auto", "-oj", "-of", output.path, "-np", "-bs", "1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        do {
            let deadline = ContinuousClock.now + .seconds(180)
            while process.isRunning {
                guard ContinuousClock.now < deadline else {
                    throw ActaError.message("Whisper tardó demasiado en transcribir un tramo.")
                }
                try await Task.sleep(for: .milliseconds(75))
            }
            try Task.checkCancellation()
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }

        guard process.terminationStatus == 0 else {
            throw ActaError.message("Whisper no pudo transcribir el audio. Comprueba que el modelo incluido esté disponible.")
        }
        return try Self.segments(from: Data(contentsOf: output.appendingPathExtension("json")))
    }

    static func segments(from data: Data) throws -> [SpeechSegment] {
        struct Transcript: Decodable {
            struct Line: Decodable {
                struct Offsets: Decodable { let from: Double }
                let offsets: Offsets
                let text: String
            }
            let transcription: [Line]
        }
        return try JSONDecoder().decode(Transcript.self, from: data).transcription.compactMap { line in
            let text = line.text.trimmed
            guard !text.isEmpty, line.offsets.from.isFinite, line.offsets.from >= 0 else { return nil }
            return SpeechSegment(offset: line.offsets.from / 1_000, text: text)
        }
    }

    private static func hasSignal(_ wav: Data) -> Bool {
        wav.withUnsafeBytes { bytes in
            guard bytes.count >= WAV.headerSize + 2 else { return false }
            for offset in stride(from: WAV.headerSize, through: bytes.count - 2, by: 2) {
                let sample = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                if abs(Int(Int16(littleEndian: sample))) >= 40 { return true }
            }
            return false
        }
    }
}
