@preconcurrency import AVFoundation
import CoreAudio
import Foundation

struct SystemAudioCapture: Sendable {
    private let tapID: AudioObjectID
    private let deviceID: AudioObjectID
    private let ioProc: AudioDeviceIOProcID

    @concurrent
    static func start(writer: AudioWriter) async throws -> Self {
        try Task.checkCancellation()

        var process = AudioObjectID(kAudioObjectUnknown)
        var pid = ProcessInfo.processInfo.processIdentifier
        var processAddress = property(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var processSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let processStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &processAddress,
            UInt32(MemoryLayout<pid_t>.size), &pid, &processSize, &process
        )

        let outputUID = try defaultOutputUID()
        let excluded = processStatus == noErr && process != kAudioObjectUnknown ? [process] : []
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: excluded)
        description.name = "Acta"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), operation: "crear la captura")
        var device = AudioObjectID(kAudioObjectUnknown)
        var registration: AudioDeviceIOProcID?

        do {
            var streamFormat = AudioStreamBasicDescription()
            var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var formatAddress = property(kAudioTapPropertyFormat)
            try check(AudioObjectGetPropertyData(tap, &formatAddress, 0, nil, &formatSize, &streamFormat),
                      operation: "leer el formato")
            guard let format = AVAudioFormat(streamDescription: &streamFormat) else {
                throw ActaError.message("El sonido del Mac usa un formato de audio incompatible.")
            }

            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Audio del Mac · Acta",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
                kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]],
            ]
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device),
                      operation: "preparar el dispositivo")
            try check(AudioDeviceCreateIOProcIDWithBlock(&registration, device, writer.queue, writer.playbackTap(format: format)),
                      operation: "conectar el dispositivo")
            guard let registration else {
                throw ActaError.message("Core Audio no pudo registrar el dispositivo de captura de Acta.")
            }
            try Task.checkCancellation()
            try check(AudioDeviceStart(device, registration), operation: "iniciar la grabación de audio")
            return Self(tapID: tap, deviceID: device, ioProc: registration)
        } catch {
            if let registration { AudioDeviceDestroyIOProcID(device, registration) }
            if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
            AudioHardwareDestroyProcessTap(tap)
            throw error
        }
    }

    func stop() {
        AudioDeviceStop(deviceID, ioProc)
        AudioDeviceDestroyIOProcID(deviceID, ioProc)
        AudioHardwareDestroyAggregateDevice(deviceID)
        AudioHardwareDestroyProcessTap(tapID)
    }

    private static func defaultOutputUID() throws -> String {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var output = AudioObjectID(kAudioObjectUnknown)
        var address = property(kAudioHardwarePropertyDefaultOutputDevice)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(system, &address, 0, nil, &size, &output),
                  operation: "encontrar la salida del Mac")
        guard output != kAudioObjectUnknown else {
            throw ActaError.message("No hay una salida de audio activa en el Mac.")
        }

        var uid: CFString?
        address = property(kAudioDevicePropertyDeviceUID)
        size = UInt32(MemoryLayout<CFString?>.size)
        try withUnsafeMutablePointer(to: &uid) { pointer in
            try check(AudioObjectGetPropertyData(output, &address, 0, nil, &size, pointer),
                      operation: "identificar la salida de audio")
        }
        guard let uid else {
            throw ActaError.message("No se pudo identificar la salida de audio del Mac.")
        }
        return uid as String
    }

    private static func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func check(_ status: OSStatus, operation: String) throws {
        if status == kAudioDevicePermissionsError {
            throw ActaError.message("macOS no permitió grabar el audio del Mac. Activa Acta en Ajustes del Sistema › Privacidad y seguridad › Grabación de pantalla y audio del sistema › Solo grabación de audio del sistema.")
        }
        guard status == noErr else {
            throw ActaError.message("Core Audio no pudo \(operation) (\(status)).")
        }
    }
}
