import Foundation
import Security

enum Keychain {
    private static let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Cue", kSecAttrAccount as String: "Gemini API key"]

    static func read() -> String? {
        var out: AnyObject?
        let q = base.merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    @discardableResult static func write(_ value: String) -> Bool {
        SecItemDelete(base as CFDictionary)
        if value.isEmpty { return true }
        return SecItemAdd(base.merging([kSecValueData as String: Data(value.utf8)]) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}

enum Gemini {
    static let model = "gemini-3.5-flash-lite"
    #if TESTING
    static let host = "http://127.0.0.1:47899"
    #else
    static let host = "https://generativelanguage.googleapis.com"
    #endif

    enum Line {
        /// One specific thing the person named or described
        case play(type: String, title: String, artist: String)
        case mix(name: String)
        case song(Song)
        /// An artist's newest releases, which only TIDAL knows
        case latest(artist: String)
    }

    private static let instructions = """
    You turn a music request into something to play. Reply only with JSON objects, one per line, no markdown.

    If the request points at one specific song, album, artist or playlist (even misspelled or only described), reply with exactly one line:
    {"do":"play","type":"track|album|artist|playlist","title":"...","artist":"..."}
    For an artist, put the name in both title and artist. Fix spelling: "weekend" as an artist is The Weeknd.

    If the request asks for an artist's new, latest or recent music, reply with exactly one line, because your own knowledge of releases is out of date:
    {"do":"latest","artist":"..."}

    Otherwise (a mood, genre, activity, era, "something like ...", "random") build a mix. First line:
    {"do":"mix","name":"a natural 1-3 word title"}
    Then 15 lines, one real, released song each, exact title and main artist:
    {"t":"...","a":"..."}
    Open with a song that nails the request straight away. Mix well-loved songs with a few less obvious ones, one song per artist unless one was asked for, \
    and vary your picks between requests. Avoid the recently played songs.
    """

    /// Lines arrive as Gemini writes them, so the first song can start before the rest exist
    static func ask(_ text: String, key: String, now: NowPlaying?, recent: [String]) -> AsyncThrowingStream<Line, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var context = "Local time: \(Date().formatted(date: .abbreviated, time: .shortened))\nVariation: \(Int.random(in: 1...9999))"
                    if let now { context += "\nPlaying now: \(now.title) by \(now.subtitle)" }
                    if !recent.isEmpty { context += "\nRecently played: " + recent.joined(separator: "; ") }
                    let body: [String: Any] = [
                        "systemInstruction": ["parts": [["text": instructions]]],
                        "contents": [["role": "user", "parts": [["text": "\(context)\n\nRequest: \(text)"]]]],
                        "generationConfig": ["thinkingConfig": ["thinkingLevel": "minimal"], "maxOutputTokens": 1500],
                    ]
                    var request = URLRequest(url: URL(string: "\(host)/v1beta/models/\(model):streamGenerateContent?alt=sse")!, timeoutInterval: 15)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        switch status {
                        case 400, 401, 403: throw GeminiError(message: "Gemini didn’t accept your API key")
                        case 429: throw GeminiError(message: "Gemini’s limit is reached for now")
                        default: throw GeminiError(message: "Gemini had a problem (\(status))")
                        }
                    }
                    var buffer = ""
                    for try await line in bytes.lines where line.hasPrefix("data:") {
                        guard let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any],
                              let candidate = (json["candidates"] as? [[String: Any]])?.first,
                              let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] else { continue }
                        for part in parts where part["thought"] as? Bool != true { buffer += part["text"] as? String ?? "" }
                        while let end = buffer.firstIndex(of: "\n") {
                            if let parsed = parse(String(buffer[..<end])) { continuation.yield(parsed) }
                            buffer.removeSubrange(...end)
                        }
                    }
                    if let parsed = parse(buffer) { continuation.yield(parsed) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func parse(_ line: String) -> Line? {
        guard let open = line.firstIndex(of: "{"), let close = line.lastIndex(of: "}"), open < close,
              let j = try? JSONSerialization.jsonObject(with: Data(line[open...close].utf8)) as? [String: Any] else { return nil }
        if let t = j["t"] as? String { return .song(Song(title: t, artist: j["a"] as? String ?? "")) }
        switch j["do"] as? String {
        case "mix": return .mix(name: j["name"] as? String ?? "Your mix")
        case "latest": return .latest(artist: j["artist"] as? String ?? "")
        case "play": return .play(type: j["type"] as? String ?? "track", title: j["title"] as? String ?? "", artist: j["artist"] as? String ?? "")
        default: return nil
        }
    }

    /// Opens the connection early so the first request skips the TLS handshake. Sends no key.
    static func warmUp() {
        var r = URLRequest(url: URL(string: host)!, timeoutInterval: 5)
        r.httpMethod = "HEAD"
        URLSession.shared.dataTask(with: r).resume()
    }
}
