import SwiftUI

@main
struct LocalsApp: App {
    @State private var player = Player()
    @State private var spotify = Spotify()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(player)
                .environment(spotify)
                .preferredColorScheme(.dark)
                .tint(.orange)
        }
    }
}

struct RootView: View {
    @Environment(Player.self) private var player
    @Environment(Spotify.self) private var spotify
    @AppStorage("server") private var address = ""
    @AppStorage("welcomed") private var welcomed = false

    var body: some View {
        Group {
    if !welcomed {
        WelcomeView()
    } else if player.songs.isEmpty {
        ConnectView(address: $address)
    } else {
        LibraryView(address: address)
    }
}
        .task {
            if !address.isEmpty { await player.connect(to: address) }
        }
        .task { await spotify.restore() }
    }
}

struct ConnectView: View {
    @Environment(Player.self) private var player
    @Binding var address: String

    var body: some View {
        VStack(spacing: 20) {
            Text("Locals")
                .font(.largeTitle.bold())
            Text("Start the server on your computer and enter the address it shows.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            TextField("192.168.1.25:8080", text: $address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding()
                .glassEffect()
                .onSubmit(connect)

            Button(action: connect) {
                Text(player.isLoading ? "Connecting…" : "Connect")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .disabled(address.isEmpty || player.isLoading)

            if let problem = player.problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(28)
    }

    private func connect() {
        Task { await player.connect(to: address) }
    }
}
