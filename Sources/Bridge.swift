import AppKit
import CryptoKit
import Network

struct Item: Codable, Hashable, Identifiable {
    var type: String
    var id: String
    var title: String
    var subtitle: String
    var art: String?
    var popularity: Double = 0
    var key: String { type + id }
}

struct Results: Codable {
    var artists: [Item] = [], albums: [Item] = [], tracks: [Item] = [], playlists: [Item] = []
}

struct NowPlaying: Codable, Equatable {
    var id: String, title: String, subtitle: String
    var art: String?
    var playing: Bool
    var `repeat`: Repeat?
}

enum Repeat: String, Codable {
    case off, all, one
    /// The order TIDAL's own button uses
    var next: Repeat { switch self { case .off: .all; case .all: .one; case .one: .off } }
    var label: String { switch self { case .off: "Repeat Off"; case .all: "Repeat All"; case .one: "Repeat This Song" } }
    var symbol: String { self == .one ? "repeat.1" : "repeat" }
}

struct Song: Codable { var title: String; var artist: String }

/// Gemini itself failed, so TIDAL alone can still answer the request
struct GeminiError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct CueError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Talks to the companion plugin inside TIDAL. Listens on 127.0.0.1 only and accepts only TIDAL's own page.
@MainActor
final class Bridge {
    nonisolated static let origin = "https://desktop.tidal.com"
    static let http: NWEndpoint.Port = 47831, ws: NWEndpoint.Port = 47832

    var onNow: (NowPlaying?) -> Void = { _ in }
    var onConnection: (Bool) -> Void = { _ in }
    private(set) var connected = false {
        didSet { if connected != oldValue { onConnection(connected) } }
    }

    private var listeners: [NWListener] = []
    private var socket: NWConnection?
    private var nextID = 0
    private var reloads = 0
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]

    private let plugin: (code: String, hash: String) = {
        let source = Bundle.main.url(forResource: "cue", withExtension: "mjs").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let hash = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12)
        return (source.replacingOccurrences(of: "__HASH__", with: hash), String(hash))
    }()

    func start() {
        listenHTTP()
        listenWS()
    }

    // MARK: Requests

    private func raw(_ op: String, _ args: [String: Any], timeout: Double) async throws -> Data {
        guard let socket, connected else { throw CueError("TIDAL isn’t connected") }
        nextID += 1
        let id = nextID
        let message = try JSONSerialization.data(withJSONObject: ["id": id, "op": op, "args": args])
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            let context = NWConnection.ContentContext(identifier: "op", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            socket.send(content: message, contentContext: context, completion: .idempotent)
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                self.pending.removeValue(forKey: id)?.resume(throwing: CueError("TIDAL took too long to answer"))
            }
        }
    }

    func call<T: Decodable>(_ op: String, _ args: [String: Any] = [:], timeout: Double = 12) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await raw(op, args, timeout: timeout))
    }

    func send(_ op: String, _ args: [String: Any] = [:]) async throws {
        _ = try await raw(op, args, timeout: 12)
    }

    // MARK: Socket

    private func parameters(_ port: NWEndpoint.Port) -> NWParameters {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        p.allowLocalEndpointReuse = true
        return p
    }

    private func listen(_ parameters: NWParameters, retry: @escaping @MainActor () -> Void, accept: @escaping @MainActor (NWConnection) -> Void) {
        let again = { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { retry() } } }
        guard let listener = try? NWListener(using: parameters) else { return again() }
        var gaveUp = false
        listener.newConnectionHandler = { c in MainActor.assumeIsolated { accept(c) } }
        listener.stateUpdateHandler = { state in
            // The port can be busy for a moment, for example while an older copy of Cue is quitting
            switch state {
            case .failed, .waiting:
                if gaveUp { return }
                gaveUp = true
                listener.cancel()
                again()
            default: break
            }
        }
        listener.start(queue: .main)
        listeners.append(listener)
    }

    private func listenWS() {
        let p = parameters(Self.ws)
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        options.maximumMessageSize = 4 << 20
        options.setClientRequestHandler(.main) { _, headers in
            let ok = headers.contains { $0.name.lowercased() == "origin" && $0.value == Bridge.origin }
            return NWProtocolWebSocket.Response(status: ok ? .accept : .reject, subprotocol: nil)
        }
        p.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listen(p, retry: { [weak self] in self?.listenWS() }) { [weak self] c in self?.adopt(c) }
    }

    private func adopt(_ c: NWConnection) {
        c.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready: self?.receive(c)
                case .failed, .cancelled: self?.drop(c)
                default: break
                }
            }
        }
        c.start(queue: .main)
    }

    private func drop(_ c: NWConnection) {
        c.cancel()
        guard socket === c else { return }
        socket = nil
        connected = false
        let waiting = pending
        pending = [:]
        waiting.values.forEach { $0.resume(throwing: CueError("TIDAL closed")) }
        onNow(nil)
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, context, _, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                if error != nil || meta?.opcode == .close || (data == nil && meta == nil) { return self.drop(c) }
                if let data { self.handle(data, from: c) }
                self.receive(c)
            }
        }
    }

    private func handle(_ data: Data, from c: NWConnection) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let payload = (try? JSONSerialization.data(withJSONObject: json["data"] ?? NSNull(), options: .fragmentsAllowed)) ?? Data()
        if let id = json["id"] as? Int {
            guard let continuation = pending.removeValue(forKey: id) else { return }
            if let error = json["error"] as? String { continuation.resume(throwing: CueError(error)) } else { continuation.resume(returning: payload) }
        } else if json["event"] as? String == "hello" {
            let old = socket
            socket = c
            if let old, old !== c { old.cancel() }
            connected = true
            // TIDAL caches the plugin, so ask it to pick up the version that ships with this app
            if (json["data"] as? [String: Any])?["version"] as? String != plugin.hash, reloads < 5 {
                reloads += 1
                let wait = Double(reloads * reloads) * 0.2 // never hammer TIDAL if it can't fetch the new version
                Task { try? await Task.sleep(for: .seconds(wait)); try? await send("reload") }
            }
        } else if json["event"] as? String == "now", c === socket {
            onNow(try? JSONDecoder().decode(NowPlaying.self, from: payload))
        }
    }

    // MARK: Plugin files

    private func listenHTTP() {
        listen(parameters(Self.http), retry: { [weak self] in self?.listenHTTP() }) { [weak self] c in
            c.start(queue: .main)
            c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                MainActor.assumeIsolated {
                    let path = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    c.send(content: self?.response(path), completion: .contentProcessed { _ in c.cancel() })
                }
            }
        }
    }

    private func response(_ path: String) -> Data {
        let about = "Lets the Cue menu bar app on this Mac search and play music."
        let body: String?
        switch path {
        case "/store.json": body = #"{"name":"Cue","author":"Cue","description":"\#(about)","plugins":["cue"]}"#
        case "/cue.json": body = #"{"name":"Cue","author":"Cue","version":"1.0","hash":"\#(plugin.hash)","description":"\#(about)"}"#
        case "/cue.mjs": body = plugin.code
        default: body = nil
        }
        let data = Data((body ?? "").utf8)
        let head = """
        HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r
        Content-Type: \(path.hasSuffix(".mjs") ? "text/javascript" : "application/json"); charset=utf-8\r
        Content-Length: \(data.count)\r
        Access-Control-Allow-Origin: \(Self.origin)\r
        Cache-Control: no-store\r
        Connection: close\r
        \r

        """
        return Data(head.utf8) + data
    }
}
