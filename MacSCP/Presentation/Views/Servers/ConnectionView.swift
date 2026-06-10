import SwiftUI

struct ConnectionView: View {
    let profile: ServerProfile?
    @ObservedObject var viewModel: ConnectionViewModel
    let onConnected: (ServerProfile, any RemoteFileProvider) async -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()

            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)

            if let profile {
                Text(profile.name)
                    .font(.largeTitle.weight(.semibold))
                Text("\(profile.protocolKind.displayName) • \(profile.username)@\(profile.host):\(profile.port)")
                    .foregroundStyle(.secondary)

                Button {
                    Task {
                        await viewModel.connect(to: profile)
                        if let provider = viewModel.provider {
                            await onConnected(profile, provider)
                        }
                    }
                } label: {
                    Label(connectButtonTitle, systemImage: "bolt.horizontal.circle")
                        .frame(minWidth: 160)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(viewModel.status == .connecting)
            } else {
                Text("Add a server to begin")
                    .font(.title2.weight(.medium))
                Text("Profiles are stored locally. Passwords go to macOS Keychain.")
                    .foregroundStyle(.secondary)
            }

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var connectButtonTitle: String {
        viewModel.status == .connecting ? "Connecting..." : "Connect"
    }
}
