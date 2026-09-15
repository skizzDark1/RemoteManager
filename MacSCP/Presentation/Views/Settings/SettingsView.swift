import SwiftUI

/// The Settings window, reachable at ⌘, like every other Mac app.
struct SettingsView: View {
    @AppStorage("appMode") private var appMode: AppMode = .remoteManager
    @AppStorage("paneLayout") private var paneLayout: PaneLayout = .single

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Mode")
                .font(Typography.heading)
                .foregroundStyle(Theme.textPrimary)

            Text("What this app is for. It changes what the sidebar offers, nothing else.")
                .font(Typography.control)
                .foregroundStyle(Theme.textMuted)
                .padding(.top, 4)

            VStack(spacing: 8) {
                ForEach(AppMode.allCases) { mode in
                    ModeCard(mode: mode, isSelected: appMode == mode) {
                        appMode = mode
                    }
                }
            }
            .padding(.top, 16)

            Divider()
                .overlay(Theme.borderSoft)
                .padding(.vertical, 20)

            Text("Panes")
                .font(Typography.heading)
                .foregroundStyle(appMode.allowsDualPane ? Theme.textPrimary : Theme.textMuted)

            Text(appMode.allowsDualPane
                 ? "Two panes let you drag between a folder and a server without the Finder."
                 : "File-manager mode is always a single pane — the sidebar is the navigation, and a split view competes with it.")
                .font(Typography.control)
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

            Picker("", selection: $paneLayout) {
                ForEach(PaneLayout.allCases) { layout in
                    Text(layout.title).tag(layout)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(!appMode.allowsDualPane)
            .padding(.top, 12)

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(width: 460, height: 430)
        .background(Theme.surface)
        .preferredColorScheme(.dark)
    }
}

/// A card rather than a radio button: each mode needs a sentence to be chosen
/// sensibly, and a label with a sentence under it is a card whether you draw the box
/// or not.
private struct ModeCard: View {
    let mode: AppMode
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? Theme.accent : Theme.textMuted)

                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.title)
                        .font(Typography.rowStrong)
                        .foregroundStyle(Theme.textPrimary)
                    Text(mode.summary)
                        .font(Typography.control)
                        .foregroundStyle(Theme.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(isSelected ? Theme.accent.opacity(0.08) : (isHovering ? Theme.surfaceRaised : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(isSelected ? Theme.accent.opacity(0.45) : Theme.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .onHover { isHovering = $0 }
    }
}
