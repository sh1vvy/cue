// Cue — companion plugin for the Cue menu bar app.
// Runs inside TIDAL (via Luna) and connects only to Cue on this Mac (127.0.0.1).
const VERSION = "__HASH__";
const SOCKET = "ws://127.0.0.1:47832";
const lib = window.require("@luna/lib");
const core = window.require("@luna/core");
const { redux, PlayState, TidalApi } = lib;

export const unloads = new Set();
let socket, alive = true;

// While TIDAL is hidden and silent, Chromium runs a page's timers as rarely as once a minute. A worker's timers and
// message channels are not slowed down, so everything that has to be prompt uses those.
const waiting = new Map();
const clock = (() => {
	const url = URL.createObjectURL(new Blob(["onmessage = ({ data: [id, ms] }) => setTimeout(() => postMessage(id), ms);"], { type: "text/javascript" }));
	const worker = new Worker(url);
	URL.revokeObjectURL(url);
	worker.onmessage = ({ data: id }) => { const fn = waiting.get(id); waiting.delete(id); fn?.(); };
	return worker;
})();
let timers = 0;
const after = (ms, fn) => { waiting.set(++timers, fn); clock.postMessage([timers, ms]); };
const soon = (fn) => {
	const { port1, port2 } = new MessageChannel();
	port1.onmessage = () => { port1.close(); fn(); };
	port2.postMessage(0);
};

const state = () => redux.store.getState();
const cover = (id, size = 160) => (id ? `https://resources.tidal.com/images/${id.split("-").join("/")}/${size}x${size}.jpg` : null);
const names = (x) => (x?.artists ?? (x?.artist ? [x.artist] : [])).map((a) => a.name).join(", ");

// #region TIDAL catalogue
const settled = performance.now() > 15_000; // installed or updated while TIDAL was already running
/** Until TIDAL has signed in, it reports the wrong country and every song looks unavailable. */
const signedIn = new Promise((done) => {
	if (settled || state().user?.meta?.id) return done();
	redux.intercept("session/LOGIN_SUCCESS", unloads, () => { soon(done); });
	after(8000, done);
});
const cache = new Map();
async function api(path, params = {}) {
	await signedIn;
	// Not TidalApi.queryArgs(): Luna remembers its first answer, which is a placeholder country if asked during startup
	const q = new URLSearchParams({ countryCode: state().session.countryCode, deviceType: "DESKTOP", locale: "en_US" });
	for (const [k, v] of Object.entries(params)) q.set(k, v);
	const url = `https://desktop.tidal.com/v1/${path}?${q}`;
	const hit = cache.get(url);
	if (hit && Date.now() - hit.at < 10 * 60_000) return hit.value;
	const value = TidalApi.getAuthHeaders()
		.then((headers) => fetch(url, { headers }))
		.then((res) => {
			if (!res.ok) throw new Error(`TIDAL ${res.status}`);
			return res.json();
		});
	cache.set(url, { at: Date.now(), value });
	value.catch(() => cache.delete(url));
	if (cache.size > 300) cache.delete(cache.keys().next().value);
	return value;
}

// Raw tracks we have seen, so they can be handed to TIDAL's store without fetching them again
const seen = new Map();
const remember = (t) => {
	seen.set(String(t.id), t);
	if (seen.size > 3000) seen.delete(seen.keys().next().value);
	return t;
};

const shape = {
	track: (t) => remember(t) && ({
		type: "track", id: String(t.id), title: t.version ? `${t.title} (${t.version})` : t.title,
		subtitle: names(t), art: cover(t.album?.cover), popularity: t.popularity ?? 0, playable: t.allowStreaming !== false && t.streamReady !== false,
	}),
	album: (a) => ({ type: "album", id: String(a.id), title: a.title, subtitle: names(a), art: cover(a.cover), popularity: a.popularity ?? 0, playable: a.allowStreaming !== false }),
	artist: (a) => ({ type: "artist", id: String(a.id), title: a.name, subtitle: "", art: cover(a.picture), popularity: a.popularity ?? 0, playable: true }),
	playlist: (p) => ({ type: "playlist", id: p.uuid, title: p.title, subtitle: p.creator?.name || "TIDAL", art: cover(p.squareImage), popularity: p.popularity ?? 0, playable: true }),
};
const list = (block, type) => (block?.items ?? []).map(shape[type]).filter((x) => x.playable);

async function search(query, types = "ARTISTS,ALBUMS,TRACKS,PLAYLISTS", limit = 8) {
	const r = await api("search/top-hits", { query, types, limit, offset: 0, includeContributors: true });
	const kind = { ARTISTS: "artist", ALBUMS: "album", TRACKS: "track", PLAYLISTS: "playlist" }[r.topHit?.type];
	return {
		top: kind ? shape[kind](r.topHit.value) : null,
		artists: list(r.artists, "artist"), albums: list(r.albums, "album"),
		tracks: list(r.tracks, "track"), playlists: list(r.playlists, "playlist"),
	};
}

const plain = (s) => (s ?? "").normalize("NFKD").replace(/\p{M}/gu, "").toLowerCase().replace(/\(.*?\)|\[.*?\]/g, "").replace(/^the /, "").replace(/[^\p{L}\p{N}]+/gu, "");

/** Find one song by title + artist. Prefers the right artist, then an exact title, then popularity. */
async function find({ title, artist }) {
	const { tracks } = await search(`${title} ${artist ?? ""}`.trim(), "TRACKS", 10);
	const t = plain(title), a = plain(artist);
	const score = (x) => {
		const xt = plain(x.title), xa = plain(x.subtitle);
		return (a && xa.includes(a) ? 4 : 0) + (xt === t ? 3 : xt.includes(t) || t.includes(xt) ? 1 : 0) + x.popularity / 100;
	};
	const best = [...tracks].sort((x, y) => score(y) - score(x))[0];
	return best && score(best) >= (a ? 4 : 1) ? best : null;
}
// #endregion

// #region Playback
// While TIDAL starts, it puts back the queue from last time. Anything played before that is lost, so requests wait for it.
const ready = new Promise((done) => {
	if (settled || (PlayState.playQueue?.elements?.length && PlayState.state !== "IDLE")) return done();
	redux.intercept("playbackControls/SET_PLAYBACK_STATE", unloads, () => { if (PlayState.playQueue?.elements?.length) soon(done); });
	// Nothing to put back
	redux.intercept("playQueue/LOAD_PLAYER_SETTINGS_FROM_LOCAL_STORAGE_SUCCESS", unloads, () => { after(500, () => { if (!PlayState.playQueue?.elements?.length) done(); }); });
	after(8000, done);
});
const needsPlayer = new Set(["play", "playTracks", "latest", "extend", "queue", "control"]);

const trackItems = (items) => (items ?? []).map((i) => i.item ?? i).filter((t) => t?.id && t.allowStreaming !== false && t.streamReady !== false && !t.isVideo && t.type !== "Music Video").map((t) => remember(t).id);

const loaders = {
	album: async (id) => trackItems((await api(`albums/${id}/items`, { limit: 100, offset: 0 })).items),
	playlist: async (id) => trackItems((await api(`playlists/${id}/items`, { limit: 100, offset: 0 })).items),
	artist: async (id) => trackItems((await api(`artists/${id}/toptracks`, { limit: 50, offset: 0 })).items),
	radio: async (id) => trackItems((await api(`tracks/${id}/radio`, { limit: 50, offset: 0 })).items),
};

/** An artist's own releases, newest first. Albums, EPs and singles live in separate lists. */
async function releases(id) {
	const pages = await Promise.all([{}, { filter: "EPSANDSINGLES" }].map((f) => api(`artists/${id}/albums`, { limit: 50, offset: 0, ...f }).catch(() => ({ items: [] }))));
	const today = new Date().toISOString().slice(0, 10);
	const own = (a) => String((a.artists?.[0] ?? a.artist)?.id) === String(id); // lead artist, not a guest on someone else's song
	const titles = new Set(); // TIDAL lists clean, explicit and Atmos versions separately
	return pages.flatMap((p) => p.items ?? [])
		.filter((a) => a.releaseDate && a.releaseDate <= today && a.allowStreaming !== false && a.streamReady !== false && own(a))
		.sort((a, b) => b.releaseDate.localeCompare(a.releaseDate) || Number(!!b.explicit) - Number(!!a.explicit))
		.filter((a) => { const t = `${a.type}${plain(a.title) || a.title}`; return !titles.has(t) && titles.add(t); });
}

/** Songs from the newest releases. A single that is also on an album is only played once. */
async function latest(id, only) {
	let found = await releases(id);
	if (only === "album") found = found.filter((a) => a.type === "ALBUM").slice(0, 1);
	// A live take or remix of an old song isn't what "new" means, unless there is nothing else
	const variant = /\b(live|remix(es|ed)?|instrumentals?|acoustic|karaoke|sped up|slowed|a ?cappella|commentary|demos?|edit)\b/i;
	const fresh = found.filter((a) => !variant.test(`${a.title} ${a.version ?? ""}`));
	const albums = (fresh.length ? fresh : found).slice(0, 8);
	const lists = await Promise.all(albums.map((a) => loaders.album(a.id).catch(() => [])));
	const titles = new Set(), ids = [];
	for (const t of lists.flat()) {
		const title = plain(seen.get(String(t))?.title);
		if (titles.has(title)) continue;
		titles.add(title);
		ids.push(t);
	}
	return { ids: ids.slice(0, 40), releases: albums.map((a) => ({ title: a.title, date: a.releaseDate, type: a.type, artist: names(a) })) };
}

/** TIDAL can only play and skip to tracks that are in its store. Fetches just the ones we have never seen. */
const load = (ids) => Promise.all(ids.map(async (id) => {
	if (state().content.mediaItems[id]) return;
	const item = seen.get(String(id)) ?? (await api(`tracks/${id}`).catch(() => null));
	if (item) redux.actions["content/LOAD_SINGLE_MEDIA_ITEM_SUCCESS"]({ mediaItem: { item, type: "track" } });
}));

const { RepeatMode } = redux;
const repeat = {
	modes: { off: RepeatMode.Off, all: RepeatMode.All, one: RepeatMode.One },
	get name() { return Object.keys(this.modes).find((k) => this.modes[k] === PlayState.repeatMode) ?? "off"; },
	set(name) { if (Object.hasOwn(this.modes, name) && name !== this.name) PlayState.setRepeatMode(this.modes[name]); },
};

let session = 0; // a newer request cancels whatever an older one was still adding

async function start(ids, { context = { type: "UNKNOWN" }, shuffle = false } = {}) {
	if (!ids.length) throw new Error("Nothing playable there");
	const mine = ++session;
	if (shuffle) {
		ids = [...ids];
		for (let i = ids.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [ids[i], ids[j]] = [ids[j], ids[i]]; }
	}
	await load(ids.slice(0, 1));
	if (mine !== session) return mine;
	if (PlayState.shuffle) PlayState.setShuffle(false);
	if (repeat.name === "one") repeat.set("off"); // it was meant for the song before
	redux.actions["playQueue/ADD_NOW"]({ context, mediaItemIds: ids, fromIndex: 0, overwritePlayQueue: true });
	PlayState.play();
	soon(() => mine === session && load(ids.slice(1))); // the rest can follow once sound is on its way
	return mine;
}

async function add(ids, next = false) {
	if (!ids.length) return;
	await load(ids);
	redux.actions[next ? "playQueue/ADD_NEXT" : "playQueue/ADD_LAST"]({ context: { type: "UNKNOWN" }, mediaItemIds: ids });
}

const ops = {
	version: () => VERSION,
	search: ({ query, types, limit }) => search(query, types, limit),
	find: ({ songs }) => Promise.all(songs.map((s) => find(s).catch(() => null))),

	/** Play one thing. A single song is followed by its radio so the music keeps going. */
	async play({ item, shuffle = false }) {
		if (item.type === "track") {
			const mine = await start([Number(item.id)]);
			loaders.radio(item.id)
				.then((ids) => mine === session && add(ids.filter((id) => String(id) !== item.id)))
				.catch(() => {});
		} else {
			const id = item.type === "playlist" ? item.id : Number(item.id);
			await start(await loaders[item.type](item.id), { context: { type: item.type, id }, shuffle });
		}
		return session;
	},
	playTracks: ({ ids, shuffle }) => start(ids.map(Number), { shuffle }),
	releases: async ({ id }) => (await latest(id)).releases,
	/** Play (or queue) an artist's newest music. Returns the title of what was started or queued. */
	async latest({ id, only, queue }) {
		const { ids, releases } = await latest(id, only);
		if (!ids.length) throw new Error("No recent releases found");
		if (queue) await add(ids.slice(0, only === "album" ? 40 : 1), true);
		else await start(ids, { context: { type: "artist", id: Number(id) } });
		return queue && only !== "album" ? seen.get(String(ids[0]))?.title ?? releases[0].title : releases[0].title;
	},
	/** Extend a running mix. Ignored when something else was started since. */
	async extend({ ids, session: s }) {
		if (s !== session) return false;
		await add(ids.map(Number));
		return true;
	},
	async queue({ item, next = true }) {
		const ids = item.type === "track" ? [Number(item.id)] : await loaders[item.type](item.id);
		await add(ids, next);
	},
	control({ action, value }) {
		switch (action) {
			case "toggle": return PlayState.playing ? PlayState.pause() : PlayState.play();
			case "play": return PlayState.play();
			case "pause": return PlayState.pause();
			case "next": return PlayState.next();
			case "previous": return PlayState.previous();
			case "shuffle": return PlayState.setShuffle(!!value, true);
			case "repeat": return repeat.set(value);
			case "seek": return PlayState.seek(value);
		}
	},
	now: () => now(),
	queueInfo: () => { const q = PlayState.playQueue, m = state().content.mediaItems; return { index: q.currentIndex, length: q.elements.length, first: q.elements.slice(0, 3).map((e) => e.mediaItemId), loaded: q.elements.filter((e) => m[e.mediaItemId]).length, state: PlayState.state, desired: PlayState.desiredState }; },
	reload: () => void soon(() => core.LunaPlugin.getByName("Cue")?.reload()),
};
// #endregion

// #region Now playing
async function now() {
	const id = PlayState.playbackContext?.actualProductId ?? PlayState.playbackControls.mediaProduct?.productId;
	if (!id) return null;
	const stored = state().content.mediaItems[id]?.item;
	const t = stored ?? (await api(`tracks/${id}`).catch(() => null));
	if (!t) return null;
	return { ...shape.track(t), art: cover(t.album?.cover, 320), album: t.album?.title ?? "", duration: t.duration ?? 0, position: PlayState.currentTime || PlayState.playTime || 0, playing: PlayState.playing, repeat: repeat.name };
}
let pushing = false;
const push = () => {
	if (pushing) return;
	pushing = true;
	soon(async () => { pushing = false; send({ event: "now", data: await now().catch(() => null) }); });
};
for (const type of ["playbackControls/SET_PLAYBACK_STATE", "playbackControls/MEDIA_PRODUCT_TRANSITION", "playbackControls/PLAY", "playbackControls/PAUSE", "playbackControls/SEEK"])
	redux.intercept(type, unloads, () => { push(); });
// Changes made through Luna don't reach intercept(), so this watches the setting itself. TIDAL's own button is covered too.
let lastRepeat = PlayState.repeatMode;
unloads.add(redux.store.subscribe(() => {
	if (PlayState.repeatMode === lastRepeat) return;
	lastRepeat = PlayState.repeatMode;
	push();
}));
// #endregion

// #region Connection to the Cue app
const send = (msg) => socket?.readyState === 1 && socket.send(JSON.stringify(msg));

function connect() {
	if (!alive) return;
	const ws = (socket = new WebSocket(SOCKET));
	ws.onopen = () => { send({ event: "hello", data: { version: VERSION } }); push(); };
	ws.onmessage = async ({ data }) => {
		const { id, op, args } = JSON.parse(data);
		try {
			if (!Object.hasOwn(ops, op)) throw new Error(`Unknown op ${op}`);
			if (needsPlayer.has(op)) await ready;
			send({ id, data: (await ops[op](args ?? {})) ?? null });
		} catch (err) {
			send({ id, error: err?.message ?? String(err) });
		}
	};
	ws.onclose = () => {
		if (!alive || socket !== ws) return;
		after(1000, connect);
	};
}
connect();
unloads.add(() => { alive = false; clock.terminate(); socket?.close(); });
// #endregion
