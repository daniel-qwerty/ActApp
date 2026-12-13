import SwiftUI

struct LiveView: View {
    let workspace: Workspace
    @State private var followsLatest = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            recordingHeader
            Divider()
            HStack {
                Label("Subtítulos en vivo", systemImage: "captions.bubble")
                    .font(.headline)
                Spacer()
                Toggle("Seguir en vivo", isOn: $followsLatest)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Desactívalo para leer fragmentos anteriores sin que la vista se desplace.")
            }

            if workspace.activeAudioProvider == .whisper {
                captionScroll(revision: workspace.liveCaptionRevision) {
                    if workspace.liveCaptions.isEmpty {
                        waiting
                    } else {
                        ForEach(workspace.liveCaptions) { pair in
                            pairedCaption(pair)
                        }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 14) {
                    streamingColumn("Original", stream: workspace.streamingOriginal, translated: false)
                    streamingColumn(workspace.activeLanguage.title, stream: workspace.streamingTranslation, translated: true)
                }
            }
        }
        .padding(28)
    }

    private var recordingHeader: some View {
        HStack(spacing: 15) {
            Circle().fill(.red).frame(width: 9, height: 9)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(workspace.selected?.displayTitle ?? "Reunión").font(.title2.bold())
                if workspace.selected?.mode == .online {
                    Label(
                        workspace.receivedSystemAudio ? "Audio del Mac detectado" : "Esperando audio del Mac",
                        systemImage: workspace.receivedSystemAudio ? "speaker.wave.2" : "speaker"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Si el Mac está reproduciendo sonido y la señal no aparece, revisa el permiso de solo audio del sistema.")
                }
                if workspace.liveStatus != "Subtítulos en vivo" {
                    Text(workspace.liveStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            ProgressView(value: workspace.level)
                .labelsHidden()
                .frame(width: 65)
                .accessibilityLabel("Nivel de audio")
            if let startedAt = workspace.startedAt {
                Text(startedAt, style: .timer)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Button("Finalizar", systemImage: "stop.fill") {
                Task { await workspace.stop() }
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(workspace.phase != .recording)
        }
    }

    private func pairedCaption(_ pair: LiveCaptionPair) -> some View {
        captionCard(at: pair.original.start) {
            VStack(alignment: .leading, spacing: 8) {
                Text(pair.original.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Original. \(pair.original.text)")
                switch pair.translation {
                case .pending:
                    Text("Traduciendo…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .unavailable:
                    Text("Traducción en vivo no disponible")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .ready(let text):
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(workspace.activeLanguage.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tint)
                        Text(text)
                            .font(.system(size: 17, weight: .medium))
                            .lineSpacing(3)
                    }
                }
            }
        }
    }

    private func streamingColumn(_ title: String, stream: StreamingCaptions, translated: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(translated ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            captionScroll(revision: stream.revision) {
                if stream.captions.isEmpty {
                    waiting
                } else {
                    ForEach(stream.captions) { caption in
                        captionCard(at: caption.start) {
                            Text(caption.text)
                                .font(translated ? .body.weight(.medium) : .body)
                                .lineSpacing(3)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func captionScroll<Content: View>(
        revision: Int, @ViewBuilder content: () -> Content
    ) -> some View {
        let rows = content()
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    rows
                    Color.clear.frame(height: 1).id("latest")
                        .accessibilityHidden(true)
                }
                .padding(.bottom, 4)
            }
            .onChange(of: revision) {
                if followsLatest { proxy.scrollTo("latest", anchor: .bottom) }
            }
            .onChange(of: followsLatest) {
                if followsLatest { proxy.scrollTo("latest", anchor: .bottom) }
            }
        }
    }

    private func captionCard<Content: View>(
        at start: Double, @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(clockText(start))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 35, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(12)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private var waiting: some View {
        Text("Esperando conversación…")
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
    }
}
