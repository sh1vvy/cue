# Cue

Play anything in TIDAL from your Mac's menu bar. Type a song, an artist, an album or a mood, and press Return.

<p>
  <img src="docs/new-music.png" width="380" alt="Typing “new olivia rodrigo” offers Olivia Rodrigo's newest releases">
  <img src="docs/search.png" width="380" alt="Typing “weekend” finds The Weeknd first">
</p>

## What you can type

| Type | What happens |
|---|---|
| `blinding lights` | Plays the song, then similar music |
| `play weekend` | Plays The Weeknd. Typos and first names are fine |
| `new olivia rodrigo` | Plays their newest releases, newest first |
| `latest album by taylor swift` | Plays the newest full album |
| `something pop`, `sad songs for a rainy night` | Makes a mix |
| `surprise me` | Picks for you |
| `queue thriller` | Adds it as the next song |
| `pause`, `skip` | Controls playback |
| `repeat this song`, `repeat off` | Controls repeat. There is a button for it too |

**⌥⇧Space** opens Cue from anywhere. **Return** plays, **⌘Return** plays next, **⌘,** opens Settings.

## What you need

- A Mac with Apple silicon and macOS 26 or later
- The TIDAL desktop app and a TIDAL subscription
- [TidaLuna](https://github.com/Inrixia/TidaLuna), a mod for the TIDAL app that lets it run plugins
- Optional: a [Gemini API key](https://aistudio.google.com/apikey) for better moods and mixes. Without one, Cue plays TIDAL playlists for moods.

## Install

1. Install TidaLuna by following [its instructions](https://github.com/Inrixia/TidaLuna#installing).
2. Download the Cue zip from the [latest release](https://github.com/sh1vvy/cue/releases/latest), unzip it, and move **Cue** to Applications.
3. Open Cue. macOS will block it the first time, because it isn't signed with an Apple developer certificate. Go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**. You can also [build it yourself](#build-it-yourself).
4. Click the Cue icon in the menu bar, then **Connect**. In TIDAL, click **Add store**, then click **Cue** in the list.
5. If you have a Gemini key, press **⌘,** and paste it in.

After you update Cue, macOS may ask whether it can use your saved Gemini key. Choose **Always Allow**.

## Privacy

- Cue has no accounts, analytics or server of its own.
- Cue and its TIDAL plugin talk to each other only on your Mac (`127.0.0.1`, ports 47831 and 47832). Searches go to TIDAL using the login already in your TIDAL app. Cue itself never receives that login.
- If you add a Gemini key, it is stored in your Keychain. For moods, and for requests Cue can't match by name, it sends Google your request, the local time, the song that is playing and your recently played songs.

## If something goes wrong

- **"TIDAL isn't answering":** quit and reopen TIDAL. TIDAL updates can remove TidaLuna. If that happened, install TidaLuna again.
- **⌥⇧Space does nothing:** another app may be using that shortcut. Clicking the menu bar icon still works.

## Build it yourself

You need Apple's Command Line Tools (`xcode-select --install`) with the macOS 26 SDK or later. Full Xcode may be needed with some newer SDKs.

```sh
./build.sh          # builds build/Cue.app
./build.sh --zip    # also packages it into dist/
```

- `Sources/` is the Mac app, in Swift.
- `Plugin/cue.mjs` is the plugin that runs inside TIDAL. It is bundled in the app, which serves it to TidaLuna and keeps it up to date.

## Disclaimer

Cue is an unofficial project. It is not affiliated with or endorsed by TIDAL, TidaLuna or Google. It relies on a modified TIDAL app, so a TIDAL update can break it, and modifying the app may go against TIDAL's terms. Use it at your own risk.

## License

[MIT](LICENSE)
