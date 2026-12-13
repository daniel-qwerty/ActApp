import AppKit
import SwiftUI

struct ActaStatusMenu: View {
    @Bindable var workspace: Workspace
    let floatingCaptions: FloatingCaptionsPanel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showFloatingCaptionsFromMenu") private var showFloatingOnStart = true
    @State private var hasPermission = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Acta").font(.headline)
                .accessibilityAddTraits(.isHeader)

            switch workspace.phase {
            case .idle:
                meetingControls
            case .starting:
                ProgressView("Preparando la grabación…").controlSize(.small)
            case .recording:
                recordingControls
            case .finishing:
                ProgressView("Finalizando la grabación…").controlSize(.small)
            case .processing(let status):
                ProgressView(status).controlSize(.small)
            }

            if let error = workspace.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            Divider()
            HStack {
                Button("Abrir Acta", systemImage: "macwindow") { showMainWindow() }
                Spacer()
                Button("Ajustes", systemImage: "gearshape") { showMainWindow(settings: true) }
            }
            .buttonStyle(.borderless)
        }
        .padding(15)
        .frame(width: 325)
    }

    @ViewBuilder
    private var meetingControls: some View {
        if workspace.canRecord {
            Picker("Audio", selection: $workspace.mode) {
                ForEach(CaptureMode.allCases) { Text($0.title).tag($0) }
            }
            Picker("Traducir a", selection: $workspace.language) {
                ForEach(LiveLanguage.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Mostrar subtítulos flotantes al iniciar", isOn: $showFloatingOnStart)
            Text(workspace.dataFlow)
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Tengo permiso para grabar", isOn: $hasPermission)
            Button("Iniciar reunión", systemImage: "record.circle", action: start)
                .buttonStyle(.borderedProminent)
                .disabled(!hasPermission)
        } else {
            Text(workspace.recordingSetupIssue ?? "Configura los proveedores de audio y texto.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Configurar proveedores", systemImage: "key") { showMainWindow(settings: true) }
                .buttonStyle(.borderedProminent)
        }
    }

    private var recordingControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle().fill(.red).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(workspace.selected?.displayTitle ?? "Grabando")
                    .lineLimit(2)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let startedAt = workspace.startedAt {
                    Text(startedAt, style: .timer)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Button(
                floatingCaptions.isVisible ? "Ocultar subtítulos flotantes" : "Mostrar subtítulos flotantes",
                systemImage: "pip"
            ) {
                floatingCaptions.toggle(workspace: workspace)
            }
            Button("Finalizar reunión", systemImage: "stop.fill") {
                Task { await workspace.stop() }
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
    }

    private func start() {
        guard hasPermission, workspace.phase == .idle else { return }
        hasPermission = false
        workspace.consent = true
        let showCaptions = showFloatingOnStart
        Task {
            await workspace.start()
            if workspace.phase == .recording {
                if showCaptions { floatingCaptions.show(workspace: workspace) }
            } else if workspace.showsSettings {
                showMainWindow(settings: true)
            }
        }
    }

    private func showMainWindow(settings: Bool = false) {
        openWindow(id: "acta")
        NSApp.activate()
        if settings { workspace.showsSettings = true }
    }
}
