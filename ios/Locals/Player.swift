import AVFoundation
import MediaPlayer
import SwiftUI

enum RepeatMode: String, CaseIterable {
    case off = "Off"
    case all = "All"
    case album = "Album"
    case one = "Song"
}

@MainActor
@Observable
final class Player {
    private(set) var songs: [Song] = []
    private(set) var current: Song?
    private(set) var cover: UIImage?
    private(set) var isPlaying = false
    private(set) var duration: Double = 0
    private(set) var shuffle = false
    private(set) var repeatMode = RepeatMode.off
    private(set) var isLoading = false
    private(set) var problem: String?

    var position: Double = 0
    @ObservationIgnored private var isSeeking = false

    // Растёт после каждой правки, чтобы приложение не показывало старую обложку
    private var coverVersion = 0

    @ObservationIgnored private var server: URL?
    @ObservationIgnored private var queue: [Song] = []
    @ObservationIgnored private let audio = AVPlayer()

    init() {
        audio.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }

        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        }

        setUpLockScreen()
    }

    // MARK: SERVER

    func connect(to address: String) async {
        guard let url = Self.serverURL(address) else {
            problem = "This address doesn't look right."
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            var request = URLRequest(url: url.appending(path: "songs"))
            request.timeoutInterval = 10
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                problem = "The server is too old. Restart it with the new main.rs."
                return
            }
            songs = try JSONDecoder().decode([Song].self, from: data)
            server = url
            problem = songs.isEmpty ? "The server has no songs." : nil
            // После правки у песни могли измениться название и альбом
            if let id = current?.id, let fresh = songs.first(where: { $0.id == id }) {
                current = fresh
                buildQueue()
                updateLockScreen()
            }
        } catch {
            problem = "Can't reach the server: \(error.localizedDescription)"
        }
    }

    // "192.168.1.25" превращаем в "http://192.168.1.25:8080"
    private static func serverURL(_ address: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "http://" + text }
        guard var parts = URLComponents(string: text), let host = parts.host, !host.isEmpty else {
            return nil
        }
        if parts.port == nil { parts.port = 8080 }
        parts.path = ""
        return parts.url
    }

    func coverURL(_ file: String) -> URL? {
        server?
            .appending(path: "cover")
            .appending(path: file)
            .appending(queryItems: [URLQueryItem(name: "v", value: String(coverVersion))])
    }

    // MARK: EDITS

    func save(_ song: Song, title: String, artist: String, album: String, cover: Data?) async throws {
        guard let server else { throw SaveError(text: "Not connected to the server.") }

        let boundary = "localsify-" + UUID().uuidString
        var body = Data()
        func add(_ name: String, _ value: Data, extra: String = "") {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\(extra)\r\n\r\n".utf8))
            body.append(value)
            body.append(Data("\r\n".utf8))
        }
        add("file", Data(song.file.utf8))
        add("title", Data(title.utf8))
        add("artist", Data(artist.utf8))
        add("album", Data(album.utf8))
        if let cover { add("cover", cover, extra: "; filename=\"cover.jpg\"") }
        body.append(Data("--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: server.appending(path: "edit"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "x-locals")

        let (answer, response) = try await URLSession.shared.upload(for: request, from: body)
        guard (response as? HTTPURLResponse)?.statusCode == 204 else {
            throw SaveError(text: String(decoding: answer, as: UTF8.self))
        }

        coverVersion += 1
        await connect(to: server.absoluteString)
        reloadCurrent()
    }

    // Файл на компьютере заменён, поэтому открываем его заново с того же места
    private func reloadCurrent() {
        guard let current, let server else { return }
        let place = position
        let wasPlaying = isPlaying
        let url = server.appending(path: "music").appending(path: current.file)
        audio.replaceCurrentItem(with: AVPlayerItem(url: url))
        seek(to: place)
        if wasPlaying { play() }
        Task { await loadCover(for: current) }
    }

    // MARK: QUEUE

    func pick(_ song: Song) {
        current = song
        buildQueue()
        start(song)
    }

    private func buildQueue() {
        guard let current else { return }
        queue = repeatMode == .album ? songs.filter { $0.album == current.album } : songs
        if shuffle {
            queue = [current] + queue.filter { $0 != current }.shuffled()
        }
    }

    func next() {
        guard let current else { return }
        var i = (queue.firstIndex(of: current) ?? -1) + 1
        if i >= queue.count {
            guard repeatMode != .off else { return }
            i = 0
        }
        if queue.indices.contains(i) { start(queue[i]) }
    }

    // Сначала к началу песни, потом к предыдущей
    func previous() {
        guard let current else { return }
        let i = queue.firstIndex(of: current) ?? 0
        if position > 3 || i == 0 {
            seek(to: 0)
        } else {
            start(queue[i - 1])
        }
    }

    private func ended() {
        if repeatMode == .one {
            seek(to: 0)
            play()
        } else {
            next()
        }
    }

    func toggleShuffle() {
        shuffle.toggle()
        buildQueue()
    }

    func changeRepeat() {
        let modes = RepeatMode.allCases
        let i = modes.firstIndex(of: repeatMode) ?? 0
        repeatMode = modes[(i + 1) % modes.count]
        buildQueue()
    }

    // MARK: PLAYER

    private func start(_ song: Song) {
        guard let server else { return }
        current = song
        position = 0
        duration = 0
        cover = nil

        let url = server.appending(path: "music").appending(path: song.file)
        audio.replaceCurrentItem(with: AVPlayerItem(url: url))
        play()
        Task { await loadCover(for: song) }
    }

    func play() {
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        audio.play()
        isPlaying = true
        updateLockScreen()
    }

    func pause() {
        audio.pause()
        isPlaying = false
        updateLockScreen()
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    // Пока палец на ползунке, время песни его не двигает
    func seeking(_ active: Bool) {
        isSeeking = active
        if !active { seek(to: position) }
    }

    func seek(to seconds: Double) {
        position = seconds
        audio.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        updateLockScreen()
    }

    private func tick(_ seconds: Double) {
        guard current != nil else { return }
        isPlaying = audio.timeControlStatus != .paused
        if !isSeeking && seconds.isFinite { position = seconds }

        let length = audio.currentItem?.duration.seconds ?? 0
        if length.isFinite && length != duration {
            duration = length
            updateLockScreen()
        }
    }

    private func loadCover(for song: Song) async {
        guard let url = coverURL(song.file),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data),
              current?.id == song.id   // за это время могла включиться другая песня
        else { return }
        cover = image
        updateLockScreen()
    }

    // MARK: SCREEN BLOCK

    private func setUpLockScreen() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let seconds = event.positionTime
            Task { @MainActor in self?.seek(to: seconds) }
            return .success
        }
    }

    private func updateLockScreen() {
        guard let current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.artist,
            MPMediaItemPropertyAlbumTitle: current.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let cover { info[MPMediaItemPropertyArtwork] = Self.artwork(cover) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // nonisolated: систему устроит вызов из любого потока
    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}

struct SaveError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}
