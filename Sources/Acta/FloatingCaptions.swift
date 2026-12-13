import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class FloatingCaptionsPanel: NSObject, NSWindowDelegate {
    private(set) var isVisible = false
    private var panel: NSPanel?
    private static let frameName = "Acta.FloatingCaptions"

    func toggle(workspace: Workspace) {
        if isVisible {
            hide()
        } else {
            show(workspace: workspace)
        }
    }

    func show(workspace: Workspace) {
        guard workspace.phase == .recording else { return }
        let panel = panel ?? makePanel(workspace: workspace)
        self.panel = panel
        panel.orderFrontRegardless()
        isVisible = true
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
    }

    func windowWillClose(_ notification: Notification) {
        isVisible = false
    }

    private func makePanel(workspace: Workspace) -> NSPanel {
        let size = NSSize(width: 550, height: 174)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.title = "Traducción en vivo"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 340, height: 112)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self

        let content = FloatingCaptionView(workspace: workspace) { [weak self] in self?.hide() }
        panel.contentView = NSHostingView(rootView: content)
        if !panel.setFrameUsingName(Self.frameName) {
            let cursor = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main {
                panel.setFrameOrigin(NSPoint(
                    x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.minY + 42
                ))
            } else {
                panel.center()
            }
        }
        panel.setFrameAutosaveName(Self.frameName)
        return panel
    }
}

private struct FloatingCaptionView: View {
    let workspace: Workspace
    let onFinish: () -> Void

    var body: some View {
        let captions = workspace.floatingTranslations
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(workspace.activeLanguage.title, systemImage: "captions.bubble")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let latest = captions.last {
                    Text(clockText(latest.start))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let latest = captions.last {
                if captions.count > 1 {
                    Text(captions[0].text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(latest.text)
                    .font(.system(size: 20, weight: .semibold))
                    .lineSpacing(2)
                    .lineLimit(4)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)
                    .accessibilityIdentifier("floatingTranslation")
            } else {
                Text(workspace.liveStatus == "Subtítulos en vivo" ? "Esperando traducción…" : workspace.liveStatus)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .onChange(of: workspace.phase) {
            if workspace.phase != .recording { onFinish() }
        }
    }
}
