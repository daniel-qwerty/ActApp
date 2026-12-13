@preconcurrency import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import Synchronization

enum WAV {
    static let sampleRate = 24_000
    static let headerSize = 44

    static func header(bytes: Int, channels: Int) -> Data {
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(bytes + 36))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(channels))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * channels * 2))
        append(UInt16(channels * 2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(bytes))
        return data
    }

    static func repair(_ url: URL) throws -> Int {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let length = Int(try file.seekToEnd())
        guard length >= headerSize, length < Int(UInt32.max) - 36 else {
            throw ActaError.message("El archivo de audio está dañado o excede el tamaño compatible.")
        }
        let bytes = (length - headerSize) / 4 * 4
        try file.truncate(atOffset: UInt64(bytes + headerSize))
        try file.seek(toOffset: 0)
        try file.write(contentsOf: header(bytes: bytes, channels: 2))
        return bytes / 4
    }

    static func monoTracks(_ stereo: Data) -> [Data?] {
        let frames = stereo.count / 4
        var mic = [Int16](repeating: 0, count: frames)
        var system = mic
        var micPeak = 0
        var systemPeak = 0
        stereo.withUnsafeBytes { bytes in
            for frame in 0..<frames {
                mic[frame] = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: frame * 4, as: Int16.self))
                system[frame] = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: frame * 4 + 2, as: Int16.self))
                micPeak = max(micPeak, abs(Int(mic[frame])))
                systemPeak = max(systemPeak, abs(Int(system[frame])))
            }
        }
        return [(mic, micPeak), (system, systemPeak)].map { samples, peak in
            guard peak > 0 else { return nil }
            return header(bytes: frames * 2, channels: 1) + samples.withUnsafeBytes { Data($0) }
        }
    }
}

private func hostSeconds() -> Double {
    CMClockGetTime(CMClockGetHostTimeClock()).seconds
}

enum Track: Sendable {
    case microphone, system
}

// Audio callbacks, conversion, mixing and file writes are serialized on queue.
final class AudioWriter: @unchecked Sendable {
    let queue = DispatchQueue(label: "app.actanotes.mac.audio")
    private let blockFrames = WAV.sampleRate / 5
    private let bufferDelay: Double
    private let file: FileHandle
    private let onAudio: @Sendable (Data, Double, Bool) -> Void
    private let onFailure: @Sendable (String) -> Void
    private var microphone = Source()
    private var system = Source()
    private var timer: DispatchSourceTimer?
    private var blocks: [Int: Block] = [:]
    private var origin: Double?
    private var lastFrame = 0
    private var writtenFrames = 0
    private var closed = false
    private var writeError: (any Error)?
    private let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: Double(WAV.sampleRate), channels: 1, interleaved: true
    )!

    private struct Source {
        var converter: AVAudioConverter?
        var nextFrame: Int?
        var inputEnd: Double?
    }

    private struct Block {
        var microphone: [Int16]
        var system: [Int16]

        init(size: Int) {
            microphone = Array(repeating: 0, count: size)
            system = microphone
        }
    }

    init(
        url: URL, bufferDelay: Double = 0.45, onAudio: @escaping @Sendable (Data, Double, Bool) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) throws {
        self.bufferDelay = bufferDelay
        try WAV.header(bytes: 0, channels: 2).write(to: url)
        file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        self.onAudio = onAudio
        self.onFailure = onFailure
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.flushReadyBlocks() }
        self.timer = timer
        timer.resume()
    }

    // AVAudioEngine invokes the tap on its own audio queue. Consume its buffer
    // synchronously on the writer queue before returning it to the engine.
    func microphoneTap() -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        { [self] buffer, time in
            let timestamp = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : .nan
            queue.sync { accept(buffer, at: timestamp, track: .microphone) }
        }
    }

    // The Core Audio callback already runs on the writer queue.
    func playbackTap(format: AVAudioFormat) -> AudioDeviceIOBlock {
        { [self] _, input, time, _, _ in
            // The mono tap follows the hardware inputs, if the output device is duplex.
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let tap = buffers.last, tap.mNumberChannels == format.channelCount,
                  tap.mDataByteSize > 0, tap.mData != nil else { return }
            var tapList = AudioBufferList(mNumberBuffers: 1, mBuffers: tap)
            withUnsafePointer(to: &tapList) { list in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list),
                      buffer.frameLength > 0 else { return }
                let timestamp = time.pointee.mFlags.contains(.hostTimeValid)
                    ? AVAudioTime.seconds(forHostTime: time.pointee.mHostTime) : .nan
                accept(buffer, at: timestamp, track: .system)
            }
        }
    }

    func accept(_ input: AVAudioPCMBuffer, at timestamp: Double, track: Track) {
        guard !closed, writeError == nil, input.frameLength > 0 else { return }
        let now = hostSeconds()
        let duration = Double(input.frameLength) / input.format.sampleRate
        let received = timestamp.isFinite && abs(timestamp - now) < 3 ? timestamp : now - duration
        let start = origin ?? received - 0.1
        origin = start

        var source = track == .microphone ? microphone : system
        let discontinuity = source.inputEnd.map { abs($0 - received) > 0.05 } ?? false
        if source.converter?.inputFormat != input.format || discontinuity {
            drain(source, track: track)
            source = Source(converter: AVAudioConverter(from: input.format, to: format))
        }
        let frame = source.nextFrame ?? Int(((received - start) * Double(WAV.sampleRate)).rounded())
        let capacity = AVAudioFrameCount(ceil(duration * format.sampleRate) + 64)
        guard let converter = source.converter,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            fail(ActaError.message("El dispositivo de audio entregó un formato incompatible."))
            return
        }

        let served = Mutex(false)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, flag in
            let firstRequest = served.withLock { used in
                let first = !used
                used = true
                return first
            }
            flag.pointee = firstRequest ? .haveData : .noDataNow
            return firstRequest ? input : nil
        }
        guard status != .error else {
            fail(error ?? ActaError.message("Falló la conversión de audio."))
            return
        }

        add(output, at: frame, track: track)
        source.nextFrame = frame + Int(output.frameLength)
        source.inputEnd = received + duration
        if track == .microphone { microphone = source } else { system = source }
    }

    private func drain(_ source: Source, track: Track) {
        guard writeError == nil, let frame = source.nextFrame, let converter = source.converter,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096) else { return }
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, flag in
            flag.pointee = .endOfStream
            return nil
        }
        if status == .error {
            fail(error ?? ActaError.message("No se pudo cerrar la conversión de audio."))
        } else {
            add(output, at: frame, track: track)
        }
    }

    private func add(_ output: AVAudioPCMBuffer, at startFrame: Int, track: Track) {
        let count = Int(output.frameLength)
        guard count > 0, let data = output.int16ChannelData else { return }
        var frame = startFrame
        var consumed = min(count, max(0, writtenFrames - frame))
        frame += consumed
        while consumed < count {
            let index = frame / blockFrames
            let offset = frame % blockFrames
            let length = min(count - consumed, blockFrames - offset)
            let samples = UnsafeBufferPointer(start: data[0] + consumed, count: length)
            var block = blocks.removeValue(forKey: index) ?? Block(size: blockFrames)
            switch track {
            case .microphone: block.microphone.replaceSubrange(offset..<(offset + length), with: samples)
            case .system: block.system.replaceSubrange(offset..<(offset + length), with: samples)
            }
            blocks[index] = block
            frame += length
            consumed += length
        }
        lastFrame = max(lastFrame, frame)
    }

    func finish() throws -> Int {
        try queue.sync {
            closed = true
            timer?.cancel()
            timer = nil
            drain(microphone, track: .microphone)
            drain(system, track: .system)
            while writtenFrames < lastFrame && writeError == nil {
                writeBlock(frameCount: min(blockFrames, lastFrame - writtenFrames))
            }
            defer { try? file.close() }
            let completeBytes = writtenFrames * 4
            try file.truncate(atOffset: UInt64(WAV.headerSize + completeBytes))
            try file.seek(toOffset: 0)
            try file.write(contentsOf: WAV.header(bytes: completeBytes, channels: 2))
            if let writeError { throw writeError }
            return writtenFrames
        }
    }

    private func flushReadyBlocks() {
        guard let origin, !closed else { return }
        let ready = Int((hostSeconds() - origin - bufferDelay) * Double(WAV.sampleRate))
        let limit = min(ready, lastFrame)
        while writtenFrames + blockFrames <= limit && writeError == nil {
            writeBlock(frameCount: blockFrames)
        }
    }

    private func writeBlock(frameCount: Int) {
        let block = blocks.removeValue(forKey: writtenFrames / blockFrames) ?? Block(size: blockFrames)
        var stereo = [Int16](repeating: 0, count: frameCount * 2)
        var mono = [Int16](repeating: 0, count: frameCount)
        var peak = 0
        var systemPeak = 0
        for index in 0..<frameCount {
            let mic = block.microphone[index]
            let remote = block.system[index]
            stereo[index * 2] = mic.littleEndian
            stereo[index * 2 + 1] = remote.littleEndian
            let sample = Int16(clamping: Int(mic) + Int(remote))
            mono[index] = sample.littleEndian
            peak = max(peak, abs(Int(sample)))
            systemPeak = max(systemPeak, abs(Int(remote)))
        }
        do {
            guard writtenFrames < WAV.sampleRate * 60 * 180 else {
                throw ActaError.message("Se alcanzó el límite de tres horas por reunión.")
            }
            try file.write(contentsOf: stereo.withUnsafeBytes { Data($0) })
            writtenFrames += frameCount
            onAudio(mono.withUnsafeBytes { Data($0) }, min(1, Double(peak) / 12_000), systemPeak >= 40)
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: any Error) {
        guard writeError == nil else { return }
        writeError = error
        onFailure(error.localizedDescription)
    }
}

@MainActor
final class AudioCapture {
    private let writer: AudioWriter
    private let mode: CaptureMode
    private var systemAudio: SystemAudioCapture?
    private var engine: AVAudioEngine?
    private var changeObserver: (any NSObjectProtocol)?

    init(
        url: URL, mode: CaptureMode, onAudio: @escaping @Sendable (Data, Double, Bool) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) throws {
        self.mode = mode
        // Online capture needs more time for both tracks to reach the mixer.
        writer = try AudioWriter(url: url, bufferDelay: mode == .online ? 0.45 : 0.2,
                                 onAudio: onAudio, onFailure: onFailure)
    }

    func start(onFailure: @escaping @Sendable (String) -> Void) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw ActaError.message("Activa el acceso al micrófono en Ajustes del Sistema › Privacidad y seguridad › Micrófono.")
        }

        if mode == .online {
            systemAudio = try await SystemAudioCapture.start(writer: writer)
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw ActaError.message("No se encontró un micrófono activo.")
        }
        input.installTap(onBus: 0, bufferSize: 2_048, format: format, block: writer.microphoneTap())
        self.engine = engine
        try engine.start()
        changeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { @Sendable _ in onFailure("Cambió el dispositivo de micrófono durante la grabación.") }
    }

    func stop() async throws -> Int {
        if let changeObserver {
            NotificationCenter.default.removeObserver(changeObserver)
            self.changeObserver = nil
        }
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        systemAudio?.stop()
        systemAudio = nil
        return try writer.finish()
    }
}
