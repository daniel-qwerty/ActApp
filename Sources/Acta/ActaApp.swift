import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct ActaApp: App {
    @State private var workspace = Workspace()
    @State private var floatingCaptions = FloatingCaptionsPanel()

    var body: some Scene {
        Window("Acta", id: "acta") {
            WorkspaceView(workspace: workspace, floatingCaptions: floatingCaptions)
                .frame(minWidth: 840, minHeight: 570)
        }
        .defaultSize(width: 1060, height: 690)
        .commands {
            CommandGroup(after: .appSettings) {
                Button("Ajustes de Acta…") { workspace.showsSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }

        MenuBarExtra {
            ActaStatusMenu(workspace: workspace, floatingCaptions: floatingCaptions)
        } label: {
            Label("Acta", systemImage: workspace.phase == .recording ? "waveform.circle.fill" : "waveform")
        }
        .menuBarExtraStyle(.window)
    }
}

private struct WorkspaceView: View {
    @Bindable var workspace: Workspace
    let floatingCaptions: FloatingCaptionsPanel
    @State private var confirmsDeletion = false

    var body: some View {
        NavigationSplitView {
            List(selection: $workspace.selectedID) {
                Section("Reuniones") {
                    ForEach(workspace.meetings) { meeting in
                        VStack(alignment: .leading, spacing: 3) {
                            Label(meeting.name, systemImage: meeting.isExample ? "doc.text" : "waveform")
                                .lineLimit(1)
                            Text(meeting.isExample ? "Ejemplo" : meeting.startStamp)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5)
                        .help(meeting.displayTitle)
                        .tag(meeting.id)
                    }
                    if workspace.meetings.isEmpty {
                        Text("Tus actas aparecerán aquí.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(workspace.phase != .idle)
            .navigationSplitViewColumnWidth(min: 200, ideal: 235, max: 300)
            .safeAreaInset(edge: .top, spacing: 0) {
                Button {
                    workspace.selectedID = nil
                } label: {
                    Label("Nueva reunión", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .keyboardShortcut("n", modifiers: .command)
                .disabled(workspace.phase != .idle)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.bar)
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Button("Ajustes", systemImage: "gearshape") { workspace.showsSettings = true }
                        .buttonStyle(.borderless)
                    Spacer()
                }
                .padding(14)
                .background(.bar)
            }
        } detail: {
            Group {
                switch workspace.phase {
                case .recording, .finishing:
                    LiveView(workspace: workspace)
                case .starting:
                    ProgressView("Preparando la captura de audio…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .processing(let task):
                    ProgressView(task)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .idle:
                    if let meeting = workspace.selected {
                        ReportView(meeting: meeting, workspace: workspace)
                            .id(meeting.id)
                    } else {
                        NewMeetingView(workspace: workspace)
                    }
                }
            }
            .navigationTitle("Acta")
            .toolbar {
                ToolbarItemGroup {
                    if workspace.phase == .recording {
                        Button(
                            floatingCaptions.isVisible ? "Ocultar subtítulos flotantes" : "Mostrar subtítulos flotantes",
                            systemImage: floatingCaptions.isVisible ? "pip.exit" : "pip.enter"
                        ) {
                            floatingCaptions.toggle(workspace: workspace)
                        }
                    }
                    if workspace.phase == .idle, let meeting = workspace.selected {
                        if !meeting.passages.isEmpty {
                            Button("Exportar Markdown", systemImage: "square.and.arrow.up") { export(meeting) }
                        }
                        if !meeting.isExample {
                            Button("Eliminar reunión", systemImage: "trash", role: .destructive) {
                                confirmsDeletion = true
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $workspace.showsSettings) {
            SettingsView(workspace: workspace)
        }
        .alert("Acta", isPresented: Binding(
            get: { workspace.error != nil }, set: { if !$0 { workspace.error = nil } }
        )) {
            Button("Aceptar") { workspace.error = nil }
        } message: {
            Text(workspace.error ?? "")
        }
        .confirmationDialog("¿Eliminar esta reunión?", isPresented: $confirmsDeletion) {
            Button("Eliminar audio y acta", role: .destructive) { workspace.removeSelected() }
        } message: {
            Text("Se borrarán la grabación y la transcripción guardadas en este Mac.")
        }
    }

    private func export(_ meeting: Meeting) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = meeting.markdownFilename
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try meeting.markdown.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                workspace.error = error.localizedDescription
            }
        }
    }
}

private struct NewMeetingView: View {
    @Bindable var workspace: Workspace

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.tint)
                        .frame(width: 48, height: 48)
                        .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                        .accessibilityHidden(true)
                    Text("Nueva reunión")
                        .font(.system(size: 36, weight: .semibold))
                    Text("Sigue la conversación en directo y guarda el acta en español e inglés.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 13) {
                    TextField("Título de la reunión", text: $workspace.title, prompt: Text("Por ejemplo, planificación semanal"))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("meetingTitle")
                    Picker("Fuente de audio", selection: $workspace.mode) {
                        ForEach(CaptureMode.allCases) { Text($0.title).tag($0) }
                    }
                    if workspace.mode == .online {
                        Text("Captura las voces de la llamada y otros sonidos del Mac. Usa auriculares para evitar eco.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Picker("Traducción en vivo", selection: $workspace.language) {
                        ForEach(LiveLanguage.allCases) { Text($0.title).tag($0) }
                    }
                }
                .padding(20)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))

                Button("Ver un acta de ejemplo", systemImage: "doc.text") { workspace.showExample() }
                    .buttonStyle(.borderless)
            }
            .controlSize(.large)
            .frame(maxWidth: 560, alignment: .leading)
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            recordingControls
        }
    }

    private var recordingControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let issue = workspace.recordingSetupIssue {
                Label(issue, systemImage: "key")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Toggle("Tengo permiso de las personas participantes para grabar.", isOn: $workspace.consent)
                Text(workspace.dataFlow)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Iniciar reunión", systemImage: "record.circle") {
                Task { await workspace.start() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(workspace.canRecord && !workspace.consent)
            .accessibilityIdentifier("startMeeting")
            .accessibilityHint(workspace.canRecord ? "Inicia la grabación" : "Abre la configuración de proveedores")
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.horizontal, 32)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}


private struct ReportView: View {
    private enum Tab: String, CaseIterable {
        case overview = "Resumen"
        case original = "Original"
        case spanish = "Español"
        case english = "English"
    }

    let meeting: Meeting
    let workspace: Workspace
    @State private var tab: Tab = .overview
    @State private var citation: Int?
    @State private var speaker: String?
    @State private var speakerName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                if meeting.isExample {
                    Text("Acta de ejemplo")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)
                }
                Text(meeting.displayTitle).font(.system(size: 30, weight: .semibold))
            }

            if meeting.brief == nil {
                HStack {
                    Text("Acta pendiente").foregroundStyle(.secondary)
                    if workspace.hasAudio(meeting) {
                        Button("Generar acta") { Task { await workspace.retry() } }
                            .help(workspace.retryDestination(for: meeting))
                    }
                }
            }

            if !meeting.passages.isEmpty {
                Picker("Vista del acta", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            if tab == .overview {
                ScrollView {
                    if let brief = meeting.brief {
                        VStack(alignment: .leading, spacing: 14) {
                            card("Resumen", icon: "text.alignleft") {
                                Text(brief.summary).textSelection(.enabled)
                            }
                            card("Decisiones", icon: "checkmark.seal") { citations(brief.decisions) }
                            card("Tareas", icon: "checklist") { citations(brief.actions) }
                            card("Para mí", icon: "person.crop.circle") {
                                if meeting.profile.name.isEmpty && meeting.profile.context.isEmpty {
                                    Text("Define tu nombre o tus proyectos en Ajustes para futuras reuniones.")
                                        .foregroundStyle(.secondary)
                                } else {
                                    citations(brief.personal)
                                }
                            }
                        }
                        .padding(.bottom, 6)
                    }
                }
            } else {
                transcript
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .alert("Nombre de la voz", isPresented: Binding(
            get: { speaker != nil }, set: { if !$0 { speaker = nil } }
        )) {
            TextField("Nombre", text: $speakerName)
            Button("Guardar") {
                if let speaker { workspace.renameSpeaker(speaker, to: speakerName) }
                speaker = nil
            }
            Button("Cancelar", role: .cancel) { speaker = nil }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    ForEach(meeting.passages) { passage in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 10) {
                                Text(clockText(passage.start))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Button(meeting.speakerName(passage.speaker)) {
                                    speakerName = meeting.speakerNames[passage.speaker] ?? ""
                                    speaker = passage.speaker
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderless)
                                .help("Cambiar el nombre de esta voz en la reunión")
                            }
                            Text(passageText(passage))
                                .textSelection(.enabled)
                                .lineSpacing(4)
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(citation == passage.id ? Color.accentColor.opacity(0.11) : .clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .id(passage.id)
                        Divider()
                    }
                }
            }
            .onAppear {
                if let citation { proxy.scrollTo(citation, anchor: .center) }
            }
        }
    }

    private func passageText(_ passage: Passage) -> String {
        switch tab {
        case .overview, .original: passage.original
        case .spanish: passage.spanish ?? "Traducción pendiente"
        case .english: passage.english ?? "Translation pending"
        }
    }

    private func card<Contents: View>(_ title: String, icon: String, @ViewBuilder contents: () -> Contents) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: icon).font(.headline)
            contents()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func citations(_ items: [Citation]) -> some View {
        if items.isEmpty {
            Text("Sin hallazgos.").foregroundStyle(.secondary)
        }
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(item.detail).textSelection(.enabled)
                Spacer(minLength: 0)
                if let passage = meeting.passages.first(where: { $0.id == item.passage }) {
                    Button(clockText(passage.start)) {
                        citation = item.passage
                        tab = .original
                    }
                    .buttonStyle(.borderless)
                    .font(.caption.monospacedDigit())
                    .help("Ver la cita en la transcripción")
                }
            }
        }
    }
}

private struct SettingsView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var profile = Profile()
    @State private var providers = ProviderSettings()
    @State private var keys = ProviderKeys()
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Ajustes de Acta")
                .font(.title2.bold())
                .padding(20)

            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    textSettings
                    audioSettings
                    DisclosureGroup("Perfil para la sección Para mí") {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Tu nombre", text: $profile.name)
                            TextField("Alias, proyectos o responsabilidades", text: $profile.context, axis: .vertical)
                                .lineLimit(2...4)
                        }
                        .padding(.top, 8)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(20)
            }
            .disabled(!loaded)

            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let error {
                    Text(error).foregroundStyle(.red).font(.callout)
                }
                HStack {
                    Text("Las claves se guardan en el Llavero de macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                    if loaded {
                        Button("Guardar", action: save)
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Reintentar acceso al Llavero", action: loadKeys)
                    }
                }
            }
            .padding(16)
        }
        .frame(width: 600, height: 555)
        .onAppear {
            profile = workspace.profile
            providers = workspace.providers
            loadKeys()
        }
    }

    private var textSettings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                Picker("Proveedor de texto", selection: $providers.text) {
                    ForEach(TextProvider.allCases) { provider in
                        Text(provider == .custom ? "Otra API" : provider.name).tag(provider)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("textProvider")

                if providers.text == .custom {
                    LabeledContent("URL de la API") {
                        TextField("URL de la API", text: $providers.customURL, prompt: Text("https://servidor.example/v1"))
                            .labelsHidden()
                    }
                }

                let keyLabel = providers.text == .custom ? "Clave de API propia (opcional)" : "Clave de API de \(providers.text.name)"
                keyField(keyLabel, text: textKey, id: "textAPIKey")
                LabeledContent("ID del modelo") {
                    TextField("ID del modelo", text: model, prompt: Text(
                        providers.text.defaultModel.isEmpty ? "Modelo de tu servidor" : providers.text.defaultModel
                    ))
                    .labelsHidden()
                }
            }
            .padding(6)
        } label: {
            Label("Traducción y resumen", systemImage: "doc.text")
        }
    }

    private var audioSettings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                Picker("Proveedor de audio", selection: $providers.audio) {
                    ForEach(AudioProvider.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("audioProvider")

                if providers.audio == .whisper {
                    Text("Whisper transcribe en tu Mac sin clave de audio. El proveedor de texto traduce los subtítulos por tramos.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if providers.text != .openAI {
                    keyField("Clave de API de OpenAI", text: $keys.openAI, id: "audioAPIKey")
                }
            }
            .padding(6)
        } label: {
            Label("Audio y subtítulos", systemImage: "waveform")
        }
    }

    private func keyField(_ label: String, text: Binding<String>, id: String) -> some View {
        LabeledContent(label) {
            SecureField(label, text: text, prompt: Text("Pega tu clave de API"))
                .labelsHidden()
                .accessibilityIdentifier(id)
        }
    }

    private var textKey: Binding<String> {
        switch providers.text {
        case .openAI: $keys.openAI
        case .deepseek: $keys.deepseek
        case .claude: $keys.claude
        case .custom: $keys.custom
        }
    }

    private var model: Binding<String> {
        let provider = providers.text
        return Binding(
            get: { providers.models[provider] ?? "" },
            set: { providers.models[provider] = $0 }
        )
    }

    private func loadKeys() {
        do {
            keys = try workspace.keys()
            error = nil
            loaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        do {
            try workspace.saveSettings(profile: profile, providers: providers, keys: keys)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
