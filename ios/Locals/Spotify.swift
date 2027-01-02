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
    private(set) var token: Token?
    private(set) var profile: Profile?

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

    private func exchange(_ code: String, verifier: String) async throws -> Token {
        try await askToken([
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code_verifier", value: verifier),
        ])
    }

    private func refresh(_ saved: String) async throws -> Token {
        try await askToken([
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: saved),
            URLQueryItem(name: "client_id", value: clientID),
        ])
    }

    private func askToken(_ fields: [URLQueryItem]) async throws -> Token {
        var form = URLComponents()
        form.queryItems = fields

        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SaveError(text: "Spotify didn't give a key.")
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Token.self, from: data)
    }

        private func loadProfile(_ token: Token) async throws -> Profile {
        var request = URLRequest(url: URL(string: "https://api.spotify.com/v1/me")!)
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SaveError(text: "Can't load your Spotify profile.")
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Profile.self, from: data)
    }

    private func use(_ key: Token) async throws {
        token = key
        if let fresh = key.refreshToken { Keychain.save(fresh) }
        profile = try await loadProfile(key)
    }

    func restore() async {
        guard token == nil, let saved = Keychain.load() else { return }
        do {
            let key = try await refresh(saved)
            try await use(key)
        } catch {
            problem = error.localizedDescription
        }
    }

    func connect(with browser: WebAuthenticationSession) async {
    problem = nil
    let verifier = makeVerifier()
    let challenge = makeChallenge(verifier)

    do {
        let answer = try await browser.authenticate(
            using: loginURL(challenge: challenge),
            callbackURLScheme: "localsmusic"
        )
        let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems
        code = items?.first { $0.name == "code" }?.value
        if let code {
            let key = try await exchange(code, verifier: verifier)
            try await use(key)
        }
    } catch {
        problem = error.localizedDescription
    }
}
}

struct Token: Decodable {
    let accessToken: String
    let expiresIn: Int
    let refreshToken: String?
}

struct Profile: Decodable {
    let displayName: String?
    let images: [Picture]
}

struct Picture: Decodable {
    let url: URL
}