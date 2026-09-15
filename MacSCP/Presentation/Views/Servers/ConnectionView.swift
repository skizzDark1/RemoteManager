import SwiftUI

struct ConnectionView: View {
    let profile: ServerProfile?
    @ObservedObject var viewModel: ConnectionViewModel
    let onConnected: (ServerProfile, any RemoteFileProvider) async -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            if let profile {
                serverCard(profile)
            } else {
                emptyState
            }

            if let errorMessage = viewModel.errorMessage {
                errorBanner(errorMessage)
                    .padding(.top, 22)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
        .background(Theme.surface)
    }

    // MARK: - Connected-to-nothing states

    private func serverCard(_ profile: ServerProfile) -> some View {
        VStack(spacing: 0) {
            icon

            Text(profile.name)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .padding(.top, 20)

            // Monospaced because it is an address, not prose — and because the digits
            // of an IP read badly in a proportional face.
            Text("\(profile.protocolKind.displayName) · \(profile.username)@\(profile.host):\(profile.port)")
                .font(Typography.numeric)
                .foregroundStyle(Theme.textMuted)
                .padding(.top, 7)

            Button {
                Task {
                    await viewModel.connect(to: profile)
                    if let provider = viewModel.provider {
                        await onConnected(profile, provider)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if isConnecting {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.textMuted)
                    } else {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11, weight: .medium))
                    }
                    Text(isConnecting ? "Connecting…" : "Connect")
                        .font(.system(size: 13, weight: .medium))
                }
                .frame(width: 180, height: 34)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isConnecting)
            .padding(.top, 26)
        }
    }

    private var icon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18)
                .fill(Theme.accent.opacity(0.10))
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Theme.accent.opacity(0.22), lineWidth: 1)
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.accent)
        }
        .frame(width: 84, height: 84)
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 18)
                    .fill(Theme.surfaceRaised)
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Theme.border, lineWidth: 1)
                Image(systemName: "server.rack")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.textMuted)
            }
            .frame(width: 84, height: 84)

            Text("Add a server to begin")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .padding(.top, 18)

            Text("Profiles are stored on this Mac. Passwords go to the macOS Keychain.")
                .font(Typography.control)
                .foregroundStyle(Theme.textMuted)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
        }
    }

    /// Errors get a bordered box rather than loose red text: a connection failure is
    /// something to read carefully, and the reason is usually a whole sentence.
    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Theme.bad)
                .padding(.top, 1)

            Text(message)
                .font(Typography.control)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: 420)
        .background(Theme.bad.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Theme.bad.opacity(0.28), lineWidth: 1)
        )
    }

    private var isConnecting: Bool {
        viewModel.status == .connecting
    }
}
