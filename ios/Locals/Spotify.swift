import CryptoKit
import SwiftUI
import AuthenticationServices

@MainActor
@Observable
final class Spotify {
    private let clientID = "34714384ea384ac9900d5503fb1263b4"
    private let redirect = "localsmusic://callback"
    private(set) var code: String?
    private(set) var problem: String?

    private func makeVerifier() -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<64).map { _ in letters.randomElement()! })
    }

    private func makeChallenge(_ verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func loginURL(challenge: String) -> URL {
        var parts = URLComponents(string: "https://accounts.spotify.com/authorize")!
        parts.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "playlist-read-private user-library-read"),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
        ]
        return parts.url!
    }

    func connect(with browser: WebAuthenticationSession) async {
    let verifier = makeVerifier()
    let challenge = makeChallenge(verifier)

    do {
        let answer = try await browser.authenticate(
            using: loginURL(challenge: challenge),
            callbackURLScheme: "localsmusic"
        )
        let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems
        code = items?.first { $0.name == "code" }?.value
    } catch {
        problem = error.localizedDescription
    }
}
}