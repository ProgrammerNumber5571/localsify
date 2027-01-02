import SwiftUI
import AuthenticationServices

struct WelcomeView: View {
    @AppStorage("welcomed") private var welcomed = false
    @State private var appeared = false
    @Environment(Spotify.self) private var spotify
    @Environment(\.webAuthenticationSession) private var browser

    var body: some View {
        ZStack {
            LinearGradient (
                colors: [.green, .blue, .red],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 16) {
                Spacer()
                Image(systemName: "music.note").font(.system(size: 72))
                Text("Locals").font(.largeTitle.bold())
                                if let profile = spotify.profile {
                    CoverImage(url: profile.images.first?.url)
                        .frame(width: 96, height: 96)
                        .clipShape(Circle())
                    Text("Hi, \(profile.displayName ?? "friend")!")
                } else {
                    Text("Welcome.")
                }
                Spacer()

                Button {
    Task { await spotify.connect(with: browser) }
} label: {
    Text(spotify.token == nil ? "Connect Spotify" : "Connected ✓")
        .frame(maxWidth: .infinity)
}
.buttonStyle(.glass)

if let problem = spotify.problem {
    Text(problem).foregroundStyle(.red)
}

                Button {
                   withAnimation { welcomed = true }
                } label:
                {
                    Text("Let's go!").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
            }
            .padding(28)
            .opacity(appeared ? 1 : 0)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.8)) {appeared = true}
        }
    }
}