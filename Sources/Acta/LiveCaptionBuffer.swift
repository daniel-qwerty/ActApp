import Foundation

struct LiveAudioWindows: Sendable {
    private let bytesPerSecond = WAV.sampleRate * 2
    private var pcm = Data()
    private var quietBytes = 0
    private var heardSpeech = false

    mutating func append(_ chunk: Data) -> Data? {
        pcm.append(chunk)
        if Self.isQuiet(chunk) {
            quietBytes += chunk.count
        } else {
            quietBytes = 0
            heardSpeech = true
        }

        // Prefer a pause and limit the wait during continuous speech.
        let naturalPause = heardSpeech && pcm.count >= bytesPerSecond && quietBytes >= bytesPerSecond * 2 / 5
        guard naturalPause || pcm.count >= bytesPerSecond * 16 / 5 else { return nil }
        return finish()
    }

    mutating func finish() -> Data? {
        guard !pcm.isEmpty else { return nil }
        let result = pcm
        pcm = Data()
        quietBytes = 0
        heardSpeech = false
        return result
    }

    private static func isQuiet(_ pcm: Data) -> Bool {
        pcm.withUnsafeBytes { bytes in
            guard bytes.count >= 2 else { return true }
            let frames = bytes.count / 2
            var energy = 0.0
            for frame in 0..<frames {
                let sample = bytes.loadUnaligned(fromByteOffset: frame * 2, as: Int16.self)
                let value = Double(Int16(littleEndian: sample))
                energy += value * value
            }
            return energy / Double(frames) < 100 * 100
        }
    }
}

struct LiveCaption: Identifiable, Equatable, Sendable {
    let id: Int
    let start: Double
    var text: String
}

struct LiveCaptionPair: Identifiable {
    enum Translation {
        case pending
        case ready(String)
        case unavailable
    }

    let original: LiveCaption
    var translation: Translation = .pending
    var id: Int { original.id }
}

struct StreamingCaptions {
    private(set) var captions: [LiveCaption] = []
    private(set) var revision = 0
    private var startsNewCaption = true
    private var lastTime = 0.0

    mutating func append(_ delta: String, at elapsed: Double) {
        guard !delta.isEmpty else { return }
        let time = max(lastTime, elapsed)
        var pause = time - lastTime > 1.4
        for character in delta {
            if character.isNewline {
                startsNewCaption = true
            } else if character.isWhitespace, let last = captions.last,
                      startsNewCaption || pause || last.text.count >= 125 ||
                        (last.text.count >= 20 && (last.text.last.map { ".!?…".contains($0) } ?? false)) {
                startsNewCaption = true
            } else if !character.isWhitespace || !startsNewCaption {
                if startsNewCaption {
                    captions.append(LiveCaption(id: captions.count, start: time, text: String(character)))
                    startsNewCaption = false
                } else {
                    captions[captions.count - 1].text.append(character)
                }
            }
            pause = false
        }
        lastTime = time
        revision += 1
    }
}

actor PendingLiveCaptions {
    private var captions: [LiveCaption] = []
    private let capacity = 4

    func append(_ caption: LiveCaption) -> Int? {
        let dropped = captions.count == capacity ? captions.removeFirst().id : nil
        captions.append(caption)
        return dropped
    }

    func takeBatch() -> [LiveCaption] {
        let batch = captions
        captions.removeAll(keepingCapacity: true)
        return batch
    }
}
