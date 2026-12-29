import Foundation

/// What a typed request means, worked out instantly on this Mac. Gemini only gets what this can't settle.
struct Request {
    enum Control: Equatable { case play, pause, next, previous, shuffle(Bool), `repeat`(Repeat) }
    var text: String
    var control: Control?
    var query = ""
    var artist: String?
    private var whole: String?
    var type: String?
    var queue = false
    /// A mood, genre or description rather than a name
    var vague = false
    var surprise = false
    /// "new songs by X": the name that has to turn out to be an artist, and what was asked for
    var fresh: Fresh?

    private static let controls: [String: Control] = [
        "pause": .pause, "stop": .pause, "pause music": .pause, "stop music": .pause, "stop the music": .pause, "pause the music": .pause, "shut up": .pause,
        "play": .play, "resume": .play, "continue": .play, "unpause": .play,
        "next": .next, "skip": .next, "next song": .next, "skip this": .next, "skip song": .next, "next track": .next, "skip this song": .next,
        "previous": .previous, "back": .previous, "go back": .previous, "last song": .previous, "previous song": .previous,
        "shuffle": .shuffle(true), "shuffle on": .shuffle(true), "shuffle off": .shuffle(false),
        "repeat": .repeat(.one), "repeat this": .repeat(.one), "repeat song": .repeat(.one), "repeat this song": .repeat(.one), "repeat one": .repeat(.one),
        "loop": .repeat(.one), "loop this": .repeat(.one), "loop song": .repeat(.one), "loop this song": .repeat(.one), "on repeat": .repeat(.one),
        "repeat all": .repeat(.all), "repeat on": .repeat(.all), "loop all": .repeat(.all),
        "repeat off": .repeat(.off), "loop off": .repeat(.off), "stop repeat": .repeat(.off), "stop repeating": .repeat(.off), "stop looping": .repeat(.off),
    ]
    static let genres: Set<String> = [
        "pop", "rock", "rap", "hip hop", "hiphop", "jazz", "blues", "lofi", "lo fi", "classical", "country", "metal", "indie", "electronic", "edm", "house",
        "techno", "ambient", "soul", "funk", "disco", "reggae", "reggaeton", "latin", "folk", "punk", "rnb", "r b", "k pop", "kpop", "bollywood", "afrobeats",
        "trance", "dubstep", "drum and bass", "dnb", "phonk", "gospel", "acoustic", "instrumental", "piano", "synthwave", "grunge", "trap", "drill", "amapiano",
    ]
    private static let vagueWords: Set<String> = [
        "something", "anything", "random", "whatever", "mood", "vibe", "vibes", "music", "songs", "tunes", "tracks", "hits", "like", "similar", "feel", "feeling",
        "chill", "sad", "happy", "upbeat", "mellow", "relaxing", "relax", "calm", "energetic", "hype", "romantic", "focus", "study", "studying", "workout", "gym",
        "running", "party", "sleep", "cooking", "driving", "morning", "evening", "rainy", "cozy", "nostalgic", "angry", "heartbroken", "motivational", "beats",
        "throwback", "oldies", "80s", "90s", "70s", "60s", "2000s", "00s", "2010s", "surprise",
    ]

    init(_ raw: String) {
        text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var s = text.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        control = Self.controls[s]
        if control != nil { return }

        s = s.cut(#"^(hey |ok |please |can you |could you |i want to (hear|listen to) |i wanna (hear|listen to) |let's (hear|play) )+"#)
        if s.has(#"^(queue|add) "#) { queue = true }
        s = s.cut(#"^(play|put on|throw on|start|listen to|queue up|queue|add|give)( me)? "#).cut(#" please$"#)
        if s.has(#" next$"#), s != text.lowercased() { queue = true; s = s.cut(#" next$"#) }
        if queue { s = s.cut(#" to (the |my )?queue$"#) }

        fresh = Self.fresh(s)

        let bare = s.cut(#"^(some|something|anything|a bit of|a little|me) "#).cut(#" (music|songs|tunes|vibes?|hits|beats)$"#)
        let words = Set(s.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        // Longer phrases without these are more likely titles, like "Party in the USA"
        let describes = words.count < 3 || s.has(#"\b(something|anything|songs?|music|tunes|vibes?|hits|beats|like|similar|for|feel|feeling|random)\b"#)
        surprise = s.has(#"^((something|anything) )?(random|whatever|surprise me|surprise|anything|something)$"#)
        vague = surprise || Self.genres.contains(bare.replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)) || (describes && !words.isDisjoint(with: Self.vagueWords))
        s = vague ? bare : s.cut(#"^some "#)

        if let m = s.firstMatch(of: /^(?:the |an? )?(album|song|track|artist|band|playlist) (?:called |named )?(.+)$/) {
            type = Self.kind(String(m.1)); s = String(m.2); vague = false
        } else if let m = s.firstMatch(of: /^(.+?) (album|song|track|playlist)$/) {
            type = Self.kind(String(m.2)); s = String(m.1); vague = false
        }
        if let m = s.firstMatch(of: /^(?:an? |the )?(?:(album|song|track|songs|music|anything|something) )?by (.+)$/) {
            // "something by drake"
            if m.1 == "album" { type = "album"; artist = String(m.2) } else if m.1 == "song" || m.1 == "track" { type = nil } else { type = "artist" }
            s = String(m.2); vague = false
        } else if let m = s.firstMatch(of: /^(.+) by (.+)$/) {
            // Kept whole too, for titles like "Stand by Me"
            whole = s
            s = String(m.1); artist = String(m.2)
            vague = false
        }
        query = s
    }

    struct Fresh { var artist: String; var only: String?; /// No word like "songs" or "by", so it could also be a title ("New Rules")
        var loose: Bool }

    private static func fresh(_ raw: String) -> Fresh? {
        let s = raw.cut(#"^what'?s "#).cut(#"^((some|something|anything|the|a|an|me|whatever|any|all)( of)? )+"#).cut(#"'?s? (that )?(just )?(came|come) out$"#)
        let new = #"(?:brand new|newest|newer|new|latest|lastest|most recent|recent|newly released)"#
        let noun = #"(stuff|music|songs?|tracks?|albums?|singles?|eps?|releases?|hits|drops?|things?|ones?)"#
        func match(_ pattern: String) -> [String?]? {
            guard let re = try? NSRegularExpression(pattern: "^" + pattern + "$"), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
        }
        let artist: String?, what: String?
        var loose = false
        if let m = match("\(new)(?: \(noun))? (?:by|from|of) (.+)") { what = m[0]; artist = m[1] }
        else if let m = match("\(new) (.+?)(?:'s?)? \(noun)") { artist = m[0]; what = m[1] }
        else if let m = match("(.+?)(?:'s?)? \(new)(?: \(noun))?") { artist = m[0]; what = m[1]; loose = m[1] == nil }
        else if let m = match("\(new) (.+)") { artist = m[0]; what = nil; loose = true }
        else { return nil }
        guard let artist, !genres.contains(artist), !vagueWords.contains(artist), artist != "brand" else { return nil }
        return Fresh(artist: artist, only: what?.hasPrefix("album") == true ? "album" : nil, loose: loose)
    }

    enum Plan {
        case latest(Item, String?)
        case ranked([(item: Item, match: Double, score: Double)], sure: Bool)
    }

    /// Decides what a request means, given a way to search TIDAL. Moods come back as not sure.
    func plan(_ find: @escaping (String) async throws -> Results) async throws -> Plan {
        if let fresh {
            async let asTitle: [(item: Item, match: Double, score: Double)] = fresh.loose ? rank(find(search)) : []
            let artist = try await Self.artist(fresh.artist, find)
            // "New Rules" and "New Order" are names, "new olivia rodrigo" is not
            let title = try await asTitle.first
            let isTitle = title.map { $0.match >= 0.95 && $0.item.popularity >= 40 } ?? false
            if let artist, !isTitle { return .latest(artist, fresh.only) }
        }
        if surprise || search.isEmpty { return .ranked([], sure: false) }
        let ranked = rank(try await find(search))
        return .ranked(ranked, sure: isSure(ranked.first))
    }

    static func artist(_ name: String, _ find: (String) async throws -> Results) async throws -> Item? {
        var r = Request("")
        r.query = name
        r.type = "artist"
        guard let best = r.rank(try await find(name)).first, best.match >= 0.78, best.item.popularity >= 30 else { return nil }
        return best.item
    }

    private static func kind(_ w: String) -> String { w == "song" ? "track" : w == "band" ? "artist" : w }

    /// What to send to TIDAL's search
    var search: String { whole ?? artist.map { $0 == query ? query : "\(query) \($0)" } ?? query }

    /// Everything TIDAL found, best guess first
    func rank(_ r: Results) -> [(item: Item, match: Double, score: Double)] {
        let all = r.artists.prefix(4) + r.albums + r.tracks + r.playlists.prefix(4)
        var seen = Set<String>()
        return all.filter { type == nil || $0.type == type }
            .map { item in
                let m = match(item)
                return (item, m, m * 100 + item.popularity * 0.6 + (item.type == "artist" ? 3 : 0) - (item.type == "playlist" && type == nil ? 25 : 0))
            }
            .sorted { $0.2 > $1.2 }
            .filter { seen.insert("\($0.0.type)|\($0.0.title.plain)|\($0.0.subtitle.plain)").inserted }
    }

    /// Sure enough to play without asking Gemini
    func isSure(_ best: (item: Item, match: Double, score: Double)?) -> Bool {
        guard let best, !vague else { return false }
        if type != nil || artist != nil { return best.match >= 0.78 }
        return best.match >= 0.8 && best.item.popularity >= 40
    }

    private func match(_ item: Item) -> Double {
        let title = item.title.plain, by = item.subtitle.plain, q = query.plain
        if let artist, artist != query {
            let a = artist.plain
            let right = by.contains(a) || by.split(separator: ",").contains { String($0).plain.likeness(a) > 0.75 }
            return max(title.likeness(q) * (right ? 1 : 0.5), whole.map { title.likeness($0.plain) } ?? 0)
        }
        if let artist { return by.likeness(artist.plain) }
        var m = title.likeness(q)
        // People say "taylor" or "rodrigo". Popularity then picks which one they mean.
        if item.type == "artist" {
            let typed = query.words, have = item.title.words
            if typed.count < have.count, let last = typed.last, last.count > 2 {
                if have.starts(with: typed) { m = max(m, 0.88) } else if have.suffix(typed.count) == typed[...] { m = max(m, 0.8) }
                else if zip(typed, have).allSatisfy({ $0.likeness($1) > 0.74 }) { m = max(m, 0.78) }
            }
        }
        // "blinding lights weeknd": every title word and every typed word has to be accounted for
        let typed = query.words, have = item.title.words, credit = item.subtitle.words
        if typed.count > have.count, !have.isEmpty, item.type == "track" || item.type == "album",
           have.allSatisfy({ w in typed.contains { $0.likeness(w) > 0.74 } }),
           typed.allSatisfy({ w in (have + credit).contains { $0.likeness(w) > 0.74 } }) { m = max(m, 0.97) }
        return m
    }
}

extension String {
    func cut(_ pattern: String) -> String { replacingOccurrences(of: pattern, with: "", options: .regularExpression) }
    func has(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }

    private var folded: String {
        folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
            .replacingOccurrences(of: #"\s*[\(\[].*?[\)\]]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: "p!nk", with: "pink").replacingOccurrences(of: "'", with: "")
    }
    var words: [String] {
        let w = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return w.count > 1 && w[0] == "the" ? Array(w.dropFirst()) : w
    }
    var plain: String { words.joined() }

    /// 1 for equal, 0 for nothing in common
    func likeness(_ other: String) -> Double {
        if self == other { return 1 }
        let a = Array(unicodeScalars.prefix(60)), b = Array(other.unicodeScalars.prefix(60))
        if a.isEmpty || b.isEmpty { return 0 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var last = row[0]
            row[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? last : Swift.min(last, row[j], row[j - 1]) + 1
                last = row[j]
                row[j] = cost
            }
        }
        return 1 - Double(row[b.count]) / Double(Swift.max(a.count, b.count))
    }
}
