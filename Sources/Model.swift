import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class Model: ObservableObject {
    enum Row: Hashable, Identifiable {
        case item(Item), latest(Item, String?), mix(String), control(String, String)
        var id: String {
            switch self {
            case .item(let i): i.key
            case .latest(let i, _): "latest" + i.id
            case .mix: "mix"
            case .control(let t, _): "control" + t
            }
        }
    }

    @Published var text = "" { didSet { if text != oldValue { edited() } } }
    @Published var rows: [Row] = []
    @Published var selected = 0
    @Published var now: NowPlaying?
    @Published var connected = false
    @Published var slowToConnect = false
    @Published var busy = false
    @Published var status: String?
    @Published var problem: String?
    @Published var settings = false
    @Published var visible = false
    @Published var hasKey = false
    @Published var hovering = false

    let bridge = Bridge()
    var close: () -> Void = {}
    private var key: String?
    private var typing: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var waiting: Task<Void, Never>?
    private var found: [String: Results] = [:]
    private var picked = false
    private var submitted = ""
    private var notice: String?
    private var recent: [String] = UserDefaults.standard.stringArray(forKey: "recent") ?? []

    static let tidal = "com.tidal.desktop"
    var everConnected: Bool { UserDefaults.standard.bool(forKey: "everConnected") }

    func start() {
        #if !TESTING
        // macOS may ask for permission here after an update, which must not freeze the app
        Task.detached {
            let saved = Keychain.read()
            await MainActor.run { if self.key == nil { self.key = saved; self.hasKey = saved != nil } }
        }
        #endif
        bridge.onNow = { [weak self] in self?.nowChanged($0) }
        bridge.onConnection = { [weak self] up in
            guard let self else { return }
            connected = up
            if up {
                UserDefaults.standard.set(true, forKey: "everConnected")
                slowToConnect = false
                if !text.isEmpty { edited() }
            }
        }
        bridge.start()
    }

    // MARK: Panel

    func opened() {
        closing?.cancel()
        settings = false
        problem = nil
        status = nil
        visible = true
        if hasKey { Gemini.warmUp() }
        if !connected { wakeTidal() }
    }

    func closed() {
        visible = false
        closing?.cancel()
        text = ""
        problem = nil
    }

    private func closeSoon() {
        closing?.cancel()
        closing = Task {
            try? await Task.sleep(for: .seconds(1.8))
            while hovering, !Task.isCancelled { try? await Task.sleep(for: .seconds(0.3)) }
            if !Task.isCancelled, text.isEmpty, !settings, problem == nil { close() }
        }
    }

    /// When Cue last opened TIDAL, which takes focus as it starts whether asked to or not
    private(set) var openedTidal = Date.distantPast

    /// Starts TIDAL behind everything else, so it is ready by the time a request is typed
    private func wakeTidal() {
        if NSRunningApplication.runningApplications(withBundleIdentifier: Self.tidal).isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.tidal) {
            let c = NSWorkspace.OpenConfiguration()
            c.activates = false
            c.hides = true
            NSWorkspace.shared.openApplication(at: url, configuration: c)
            openedTidal = Date()
        }
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: .seconds(everConnected ? 20 : 4))
            if !Task.isCancelled, !connected { slowToConnect = true }
        }
    }

    func connectTidal() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.tidal) else { problem = "TIDAL isn’t installed"; return }
        let link = URL(string: "tidaluna://settings/store?installFromUrl=http://127.0.0.1:\(Bridge.http.rawValue)/store.json")!
        NSWorkspace.shared.open([link], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Typing

    private func edited() {
        typing?.cancel()
        closing?.cancel()
        problem = nil
        picked = false
        let r = Request(text)
        guard !r.text.isEmpty else { rows = []; selected = 0; return }
        status = nil
        if let c = r.control { rows = [Self.row(c)]; selected = 0; return }
        if r.vague, r.fresh == nil { rows = [.mix(r.text)] + rows.filter { if case .item = $0 { true } else { false } }.prefix(3); selected = 0 }
        typing = Task {
            try? await Task.sleep(for: .milliseconds(90))
            if Task.isCancelled { return }
            guard let plan = try? await r.plan(search), !Task.isCancelled else { return }
            show(r, plan)
        }
    }

    /// One TIDAL search. Pressing Return reuses what typing already fetched.
    private func search(_ query: String) async throws -> Results {
        if let hit = found[query] { return hit }
        let results: Results = try await bridge.call("search", ["query": query, "limit": 8])
        if found.count > 60 { found = [:] }
        found[query] = results
        return results
    }

    private func artist(named name: String) async -> Item? {
        try? await Request.artist(name, search)
    }

    private func playLatest(_ artist: Item, only: String?, queue: Bool) async throws {
        try Task.checkCancellation()
        status = "New from \(artist.title)"
        let title: String = try await bridge.call("latest", ["id": artist.id, "only": only ?? "", "queue": queue])
        if queue { status = "\(title) is up next" }
    }

    private func show(_ r: Request, _ plan: Request.Plan) {
        let ranked: [(item: Item, match: Double, score: Double)], sure: Bool
        switch plan {
        case .latest(let artist, let only):
            rows = [.latest(artist, only), .item(artist)]
            selected = picked ? min(selected, 1) : 0
            return
        case .ranked(let r, let s): (ranked, sure) = (r, s)
        }
        let old = selected < rows.count ? rows[selected] : nil
        var new: [Row] = ranked.filter { $0.match > 0.3 || $0.item.popularity > 40 }.prefix(5).map { .item($0.item) }
        if !sure, r.vague || hasKey { new = [.mix(r.text)] + new.prefix(4) }
        rows = new
        selected = picked ? (old.flatMap { new.firstIndex(of: $0) } ?? 0) : 0
    }

    private static func row(_ c: Request.Control) -> Row {
        switch c {
        case .play: .control("Play", "play.fill")
        case .pause: .control("Pause", "pause.fill")
        case .next: .control("Next Song", "forward.fill")
        case .previous: .control("Previous Song", "backward.fill")
        case .shuffle(let on): .control(on ? "Shuffle On" : "Shuffle Off", "shuffle")
        case .repeat(let mode): .control(mode.label, mode.symbol)
        }
    }

    func move(_ by: Int) {
        guard !rows.isEmpty else { return }
        picked = true
        selected = min(max(selected + by, 0), rows.count - 1)
    }

    // MARK: Playing

    func submit(queue: Bool = false) {
        var r = Request(text)
        guard !r.text.isEmpty else { return }
        if queue { r.queue = true }
        let choice: Row? = picked && selected < rows.count ? rows[selected] : nil
        run(r, choice)
    }

    func choose(_ row: Row) { run(Request(text), row) }
    func mood(_ m: String) { run(Request(m), nil) }

    private func run(_ r: Request, _ choice: Row?) {
        typing?.cancel()
        work?.cancel()
        submitted = text
        closing?.cancel()
        problem = nil
        notice = nil
        busy = true
        work = Task {
            do {
                try await waitForTidal()
                try await perform(r, choice)
                try Task.checkCancellation()
                finished(r)
                if let notice { problem = notice }
                closeSoon()
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                busy = false
                status = nil
                problem = error.localizedDescription
            }
        }
    }

    /// Music is on: clear the request, unless something new is being typed already
    private func finished(_ r: Request) {
        busy = false
        let kept = r.queue ? status : nil
        if text == submitted { text = "" }
        status = kept
    }

    private func waitForTidal() async throws {
        if connected { return }
        status = "Opening TIDAL"
        wakeTidal()
        for _ in 0..<250 {
            try await Task.sleep(for: .milliseconds(100))
            if connected { return }
        }
        throw CueError("Couldn’t reach TIDAL")
    }

    private func perform(_ r: Request, _ choice: Row?) async throws {
        if let c = r.control {
            switch c {
            case .play: try await control("play")
            case .pause: try await control("pause")
            case .next: try await control("next")
            case .previous: try await control("previous")
            case .shuffle(let on): try await bridge.send("control", ["action": "shuffle", "value": on])
            case .repeat(let mode): try await bridge.send("control", ["action": "repeat", "value": mode.rawValue])
            }
            return
        }
        if case .item(let item)? = choice { return try await play(item, queue: r.queue) }
        if case .latest(let a, let only)? = choice { return try await playLatest(a, only: only, queue: r.queue) }

        var ranked: [(item: Item, match: Double, score: Double)] = []
        if choice == nil, !r.vague || r.fresh != nil {
            switch try await r.plan(search) {
            case .latest(let artist, let only): return try await playLatest(artist, only: only, queue: r.queue)
            case .ranked(let r2, let sure):
                ranked = r2
                if sure { return try await play(r2[0].item, queue: r.queue) }
            }
        }
        if let key {
            do { return try await ask(r, key: key) } catch {
                if Task.isCancelled || error is CancellationError || error is CueError { throw error }
                notice = "\((error as? GeminiError)?.message ?? "Couldn’t reach Gemini"). Used TIDAL’s own search instead."
            }
        }
        try await playWithoutGemini(r, ranked)
    }

    /// Moods become TIDAL's own playlists when there is no Gemini key (or Gemini is unreachable)
    private func playWithoutGemini(_ r: Request, _ ranked: [(item: Item, match: Double, score: Double)]) async throws {
        if let best = ranked.first, best.match >= 0.5 { return try await play(best.item, queue: r.queue) }
        let query = r.surprise ? ["Pop Hits", "Indie", "Soul Classics", "90s Hits", "Disco", "R&B", "Rock Classics", "Electronic", "Jazz", "Funk"].randomElement()! : r.query
        let results: Results = try await bridge.call("search", ["query": query, "types": "PLAYLISTS", "limit": 10])
        // For something that isn't a mood, an unrelated playlist is worse than no answer
        let words = Set(query.words)
        let options = r.vague ? results.playlists : results.playlists.filter { !words.isDisjoint(with: $0.title.words) }
        guard let pick = options.max(by: { $0.popularity < $1.popularity }) else { throw CueError("Nothing found for “\(r.text)”") }
        try await play(pick, queue: r.queue, shuffle: true)
    }

    private func play(_ item: Item, queue: Bool, shuffle: Bool = false) async throws {
        try Task.checkCancellation() // a newer request has taken over
        let json = ["type": item.type, "id": item.id]
        if queue {
            try await bridge.send("queue", ["item": json])
            status = "\(item.title) is up next"
        } else {
            status = item.title
            try await bridge.send("play", ["item": json, "shuffle": shuffle])
        }
    }

    private func ask(_ r: Request, key: String) async throws {
        status = "Finding the right songs"
        var session: Int?
        var used = Set<String>()
        var batch: [Song] = []

        func flush() async throws {
            guard !batch.isEmpty else { return }
            let songs = batch.map { ["title": $0.title, "artist": $0.artist] }
            batch = []
            let hits: [Item?] = try await bridge.call("find", ["songs": songs])
            try Task.checkCancellation()
            let ids = hits.compactMap { $0 }.filter { used.insert($0.id).inserted }
            guard !ids.isEmpty else { return }
            if r.queue {
                for i in ids.prefix(1) where session == nil { try await play(i, queue: true); session = -1 }
            } else if let session {
                let _: Bool = try await bridge.call("extend", ["ids": ids.map(\.id), "session": session])
            } else {
                session = try await bridge.call("playTracks", ["ids": ids.map(\.id)])
                finished(r)
                closeSoon()
            }
        }

        do {
            for try await line in Gemini.ask(r.text, key: key, now: now, recent: recent) {
                try Task.checkCancellation()
                switch line {
                case .mix: break
                case .play(let type, let title, let artist):
                    var exact = Request("")
                    exact.query = title
                    exact.type = type
                    if type != "artist", type != "playlist", !artist.isEmpty { exact.artist = artist }
                    guard let best = exact.rank(try await search(exact.search)).first, best.match >= 0.5 else { throw CueError("TIDAL doesn’t have “\(title)”") }
                    return try await play(best.item, queue: r.queue)
                case .latest(let name):
                    guard let a = await artist(named: name) else { throw CueError("TIDAL doesn’t have “\(name)”") }
                    return try await playLatest(a, only: nil, queue: r.queue)
                case .song(let s):
                    batch.append(s)
                    // The first song goes out alone so music starts right away
                    if session == nil || batch.count >= 5 { try await flush() }
                }
            }
            try await flush()
        } catch {
            // Music is already going, a mix that ends early is fine
            if session == nil || error is CancellationError { throw error }
        }
        if session == nil { throw CueError("Nothing found for “\(r.text)”") }
    }

    func control(_ action: String) async throws { try await bridge.send("control", ["action": action]) }
    func tap(_ action: String) {
        closing?.cancel()
        Task { try? await control(action) }
    }

    func tapRepeat() {
        closing?.cancel()
        let mode = (now?.repeat ?? .off).next
        now?.repeat = mode // shows at once, TIDAL confirms right after
        Task { try? await bridge.send("control", ["action": "repeat", "value": mode.rawValue]) }
    }

    private func nowChanged(_ n: NowPlaying?) {
        if let n, n.id != now?.id {
            recent.removeAll { $0 == "\(n.title) – \(n.subtitle)" }
            recent.append("\(n.title) – \(n.subtitle)")
            recent = Array(recent.suffix(25))
            UserDefaults.standard.set(recent, forKey: "recent")
        }
        now = n
    }

    #if TESTING
    func testKey(_ k: String) { key = k.isEmpty ? nil : k; hasKey = key != nil }
    #endif

    // MARK: Settings

    func save(key new: String) {
        let k = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Keychain.write(k) else { problem = "Couldn’t save the key to your Keychain"; return }
        key = k.isEmpty ? nil : k
        hasKey = key != nil
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { problem = "macOS didn’t allow that. Try System Settings › Login Items." }
        }
    }
}
