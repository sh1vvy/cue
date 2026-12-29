import SwiftUI

struct PanelView: View {
    @ObservedObject var model: Model
    @FocusState private var focused: Bool
    static let width: CGFloat = 380, margin: CGFloat = 28

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(width: Self.width)
                .clipShape(.rect(cornerRadius: 26, style: .continuous))
                .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
                .scaleEffect(model.visible ? 1 : 0.94, anchor: .top)
                .opacity(model.visible ? 1 : 0)
                .onHover { model.hovering = $0 }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Self.margin)
        .padding(.top, 6)
        .animation(.spring(duration: 0.28, bounce: 0.18), value: model.visible)
        .onChange(of: model.visible) { _, v in if v { focused = true } }
        .onChange(of: model.settings) { _, s in if !s { focused = true } }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if model.settings {
                SettingsView(model: model).transition(.opacity)
            } else {
                field
                if let problem = model.problem { note(problem) }
                if !model.rows.isEmpty { rows } else { idle }
            }
        }
        .animation(.spring(duration: 0.3, bounce: 0.12), value: model.rows)
        .animation(.spring(duration: 0.3, bounce: 0.12), value: model.settings)
        .animation(.spring(duration: 0.3, bounce: 0.12), value: model.now)
        .animation(.spring(duration: 0.3, bounce: 0.12), value: model.problem)
        .animation(.spring(duration: 0.3, bounce: 0.12), value: model.slowToConnect)
    }

    private var field: some View {
        HStack(spacing: 12) {
            Image(systemName: model.busy ? "waveform" : "magnifyingglass")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
                .symbolEffect(.variableColor.iterative, isActive: model.busy)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22)
            TextField("", text: $model.text, prompt: Text(model.status ?? (model.busy ? "Finding it" : "What do you want to hear?")))
                .textFieldStyle(.plain)
                .font(.system(size: 19))
                .focused($focused)
                .accessibilityLabel("What do you want to hear?")
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 52).padding(.trailing, 18).padding(.bottom, 12)
    }

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { i, row in
                RowView(row: row, selected: i == model.selected, smart: model.hasKey)
                    .onTapGesture { model.choose(row) }
            }
        }
        .padding(.horizontal, 8).padding(.bottom, 8)
    }

    @ViewBuilder private var idle: some View {
        if !model.connected && model.slowToConnect {
            ConnectView(model: model)
        } else {
            VStack(spacing: 12) {
                if let now = model.now { NowView(now: now, model: model) }
                HStack(spacing: 6) {
                    ForEach(["Pop", "Chill", "Focus", "Party"], id: \.self) { m in chip(m) { model.mood("something \(m.lowercased())") } }
                    chip("Surprise Me") { model.mood("surprise me") }
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 14)
        }
    }

    private func chip(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize().padding(.horizontal, 10)
                .frame(maxWidth: .infinity).frame(height: 28).contentShape(.capsule)
        }
        .buttonStyle(Soft(shape: .capsule))
    }
}

/// A quiet fill that answers hover and press
struct Soft: ButtonStyle {
    var shape: AnyShape
    var resting = 0.07
    init(shape: some Shape, resting: Double = 0.07) { self.shape = AnyShape(shape); self.resting = resting }
    func makeBody(configuration: Configuration) -> some View { Inner(c: configuration, shape: shape, resting: resting) }
    private struct Inner: View {
        let c: Configuration, shape: AnyShape, resting: Double
        @State private var hover = false
        var body: some View {
            c.label
                .background(shape.fill(.primary.opacity(c.isPressed ? 0.2 : hover ? 0.13 : resting)))
                .scaleEffect(c.isPressed ? 0.95 : 1)
                .animation(.spring(duration: 0.2), value: c.isPressed)
                .animation(.easeOut(duration: 0.12), value: hover)
                .onHover { hover = $0 }
        }
    }
}

struct Art: View {
    let url: String?, size: CGFloat, round: Bool
    var symbol = "music.note"
    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:)), transaction: .init(animation: .easeOut(duration: 0.2))) { phase in
            if let image = phase.image { image.resizable().scaledToFill() } else {
                ZStack { Rectangle().fill(.primary.opacity(0.08)); Image(systemName: symbol).font(.system(size: size * 0.4)).foregroundStyle(.secondary) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: round ? size / 2 : size * 0.18, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct RowView: View {
    let row: Model.Row, selected: Bool, smart: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            switch row {
            case .item(let i):
                Art(url: i.art, size: 38, round: i.type == "artist", symbol: i.type == "artist" ? "music.microphone" : "music.note")
                labels(i.title, i.type == "artist" ? "Artist" : i.type == "track" ? i.subtitle : "\(i.type.capitalized) · \(i.subtitle)")
            case .latest(let i, let only):
                Art(url: i.art, size: 38, round: true, symbol: "music.microphone")
                labels(only == "album" ? "Latest album from \(i.title)" : "New from \(i.title)", "Newest first")
            case .mix(let t):
                badge(smart ? "sparkles" : "music.note.list")
                labels(t.prefix(1).uppercased() + t.dropFirst(), smart ? "Make a mix" : "Find a playlist")
            case .control(let t, let s):
                badge(s)
                labels(t, nil)
            }
            Spacer(minLength: 0)
            if selected { Image(systemName: "return").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary) }
        }
        .padding(7)
        .background(.primary.opacity(selected ? 0.1 : hover ? 0.05 : 0), in: .rect(cornerRadius: 18, style: .continuous))
        .contentShape(.rect)
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func badge(_ s: String) -> some View {
        Image(systemName: s).font(.system(size: 16, weight: .medium)).frame(width: 38, height: 38)
            .background(.primary.opacity(0.08), in: .rect(cornerRadius: 7, style: .continuous))
    }
    private func labels(_ title: String, _ sub: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
            if let sub, !sub.isEmpty { Text(sub).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
        }
    }
}

struct NowView: View {
    let now: NowPlaying
    @ObservedObject var model: Model
    private var mode: Repeat { now.repeat ?? .off }
    var body: some View {
        HStack(spacing: 12) {
            Art(url: now.art, size: 52, round: false).id(now.art).transition(.scale(scale: 0.85).combined(with: .opacity))
            VStack(alignment: .leading, spacing: 2) {
                Text(now.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(now.subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            .contentTransition(.opacity)
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                button("backward.fill", "Previous", 13) { model.tap("previous") }
                button(now.playing ? "pause.fill" : "play.fill", now.playing ? "Pause" : "Play", 18) { model.tap("toggle") }
                button("forward.fill", "Next", 13) { model.tap("next") }
                button(mode.symbol, mode.label, 13) { model.tapRepeat() }
                    .foregroundStyle(mode == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .help(mode.label)
            }
        }
    }
    private func button(_ symbol: String, _ label: String, _ size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).contentTransition(.symbolEffect(.replace)).frame(width: 31, height: 34).contentShape(.circle)
        }
        .buttonStyle(Soft(shape: .circle, resting: 0))
        .accessibilityLabel(label)
    }
}

struct ConnectView: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.everConnected ? "TIDAL isn’t answering" : "Connect TIDAL").font(.system(size: 14, weight: .semibold))
            Text(model.everConnected
                ? "Quit and reopen TIDAL. If a TIDAL update removed Luna, install Luna again, then connect."
                : "TIDAL will ask to add Cue. Click Add store, then click Cue in the list.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Connect") { model.connectTidal() }.buttonStyle(.glassProminent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.bottom, 18)
    }
}

struct SettingsView: View {
    @ObservedObject var model: Model
    @State private var key = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Settings").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Done") { commit(); if model.problem == nil { model.settings = false } }.buttonStyle(.glass).keyboardShortcut(.defaultAction)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Gemini API key").font(.system(size: 13, weight: .medium))
                SecureField("", text: $key, prompt: Text(model.hasKey ? "Saved. Paste a new one to replace it" : "Paste your key"))
                    .textFieldStyle(.plain).textContentType(.oneTimeCode).focused($focused)
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(.primary.opacity(0.07), in: .capsule)
                    .accessibilityLabel("Gemini API key")
                HStack {
                    Text("Used for moods and mixes. Kept in your Keychain.").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    if model.hasKey { Button("Remove") { model.save(key: "") }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
            HStack {
                Text("Open at login").font(.system(size: 13, weight: .medium))
                Spacer()
                Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
                    .toggleStyle(.switch).labelsHidden()
            }
            HStack { Text("Open from anywhere").font(.system(size: 13, weight: .medium)); Spacer(); Text("⌥⇧ Space").font(.system(size: 13)).foregroundStyle(.secondary) }
            if let p = model.problem { Text(p).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .padding(18)
        .onAppear { focused = true }
    }
    private func commit() { model.problem = nil; if !key.isEmpty { model.save(key: key); key = "" } }
}
