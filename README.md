# Prompter

A no-frills iPhone teleprompter: your script sits at the top of the screen near the front
camera, follows your voice (or scrolls at a fixed pace), and records you with a 3-2-1
countdown. After a take you tap the video to watch it and tap **Save Video** to put it in
Photos. It keeps only the parts that get used.

On an iPad the same app runs in **glass mode**: the iPad lies flat under a beam-splitter
teleprompter, shows only the mirrored script on black, and is driven from a page on your Mac
(load the script, play, pause, move, change speed and size) so you never touch the iPad.

**Want it on your own device?** Prompter is not on the App Store. You build it once with Xcode,
which is free, and put it on your own iPhone or iPad. [INSTALL.md](INSTALL.md) walks through
every step. It takes about 20 minutes.

## What it does

| Area | Behaviour |
|---|---|
| Script | Pencil button (top right) opens the editor: type, **Paste** (replaces the draft), **Import file** (.txt, .md, .rtf), **Clear**. Word count and read time at the bottom. Cancel keeps the old script. |
| Speech recognition | Reads along with you on device. Spoken words fade; the line you are on stays near the top, close to the camera. Drag the text to jump; reading resumes from the line you drag onto the reading line. |
| Fixed speed | Scrolls at a steady pace. − / + change it in 5 % steps (hold to repeat). 45 % ≈ 150 words a minute, at any font size. |
| Language | Speech mode row. English (US) by default; UK, AU, CA, IN English, Spanish, French, German, Italian, Portuguese (BR) when the phone supports them. |
| Text settings | Sliders button: Open Sans, size 16–50, left / centre / right, mirror camera. Changes show live. |
| Transport (camera off) | ◀ back one line (hold: back to the top), ▶ play / pause, ▶ forward one line. Tap the text to play / pause too. |
| Camera | Camera button (bottom right). Front camera, mirrored by default (preview and saved video match). Top shows timer, input level and the live microphone; tap the microphone to switch to a USB, Lightning or wireless-lav receiver input. |
| Hide controls | Chevron button above the panel collapses everything but the record button. |
| Record | 3-2-1 countdown, then the script starts moving. Tap the text to pause or resume the script without stopping the take. Tap the record button during the countdown to cancel. A script that was finished starts again from the top. |
| Preview | Tap the video to play or pause. **Save Video** writes it to Photos in one tap. Trash deletes. Closing an unsaved take asks first. |
| iPad glass mode | On by default on iPad. Black screen with only the script, flipped left to right (upside down too, if your rig needs it), reading line a third of the way down, size up to 120, screen never sleeps. Two fingers, two taps to leave it; the switch is in text settings. |
| Mac remote (iPad) | A page on your Mac at http://127.0.0.1:4848: paste a script or open a .txt/.md file and press **Load on iPad**; play/pause, back or forward a line, back to the top, speed, voice or fixed, size, alignment, both flips. The page highlights the iPad's line, fades the words already spoken in voice mode, and clicking a line moves the iPad there. |
| Canvas (iPad) | The page's **Canvas** tab shows the iPad's screen as you see it in the glass. Drag the box's four edges to place the text, and drag the yellow reading line to your camera. The iPad follows as you drag and remembers the box. **Reset to full screen** puts the standard layout back. |

Deliberately left out: video/audio/live-stream modes, timed and
words-per-minute scrolling, cue indicator, progress bar, countdown timer, typeface picker,
share sheet, trim/resize/speed/subtitle/logo editing. The iPad remote also leaves out
control from a phone or over the internet, more than one iPad or Mac, editing on the
iPad while in glass mode, and recording on the iPad.

## Install on your iPhone or iPad

New to Xcode? Follow [INSTALL.md](INSTALL.md), which walks through every step.

One-time setup:

0. Give the app your own bundle identifier (see INSTALL.md, step 4). Apple needs it to be unique.

1. Xcode › Settings › Accounts: add your Apple ID (a free account works).
2. Plug the iPhone or iPad in by cable and unlock it. Trust the Mac if asked.
3. On the device: Settings › Privacy & Security › Developer Mode › On (it restarts). The
   switch only appears after the device has been plugged into this Mac once.

Then either:

```bash
Scripts/install-device.sh ipad
```

(`iphone` for the phone; with nothing after it, it uses the one device that is plugged in), or
open `Prompter.xcodeproj` in Xcode, pick the device at the top, and press Run (⌘R).
If you use Xcode, select the **Prompter** target › Signing & Capabilities and choose your team once.

First launch on a free account: Settings › General › VPN & Device Management ›
your Apple ID › Trust. Apps signed with a free account stop opening after 7 days; run the
install again to refresh (a paid developer account lasts a year).

## Mac remote

Start it on the Mac (Node is all it needs; nothing to install):

```bash
node remote/server.mjs --open
```

It opens
http://127.0.0.1:4848 and keeps running until you press Ctrl-C.

Prefer an app? `Scripts/build-mac.sh` builds **Prompter Remote** (in `mac/`) and puts it in
`~/Applications`. It shows the same page in its own window, starts the remote when it opens and
stops it when it quits. It still needs Node. Quit it before you rebuild.

First time only:

1. Open Prompter on the iPad, on the same Wi-Fi as the Mac. Allow **Local Network** when the
   iPad asks (Settings › Privacy & Security › Local Network › Prompter, if you missed it).
2. The Mac page shows "An iPad is asking to connect". Press **Allow**. macOS may ask whether
   node can accept incoming connections: allow it, or the iPad cannot reach the Mac.

After that the iPad finds the Mac by itself whenever both are running, and reconnects within
a few seconds after a relaunch or a Wi-Fi drop. Keys on the page: space plays and pauses,
↑ and ↓ move a line, − and + change the speed.

Placing the text: open the **Canvas** tab and drag the box's edges and the reading line. With
an edge or the reading line selected (Tab reaches them), the arrow keys move it a little and
Shift with an arrow moves it more. The box stops at two lines tall and a fifth of the screen
wide. After updating Prompter, stop the remote (Ctrl-C), start it again and reload the page.

How it is kept private: the page only answers on this Mac (127.0.0.1) and refuses requests
from other websites. The iPad link (port 4849) talks only to paired iPads, which prove
themselves with a key made at Allow; the iPad keeps it in its Keychain and checks the Mac's
proof in return. One limit: an iPad that has never paired trusts the first Prompter remote it
meets, so on a shared network someone running their own remote could, before you pair,
receive the script the iPad sends. Pair at home or in the studio first; after that the iPad only
talks to that Mac. Pairing data lives in `~/Library/Application Support/Prompter Remote/`.

Pairing again (a new Mac, or that folder was deleted, which gives the remote a new identity):
the iPad says on the glass that the remote is not the one it paired with, or no longer knows it.
Leave glass mode (two fingers, two taps), open text settings (sliders button), press
**Forget the paired Mac**, then **Allow** on the Mac page.

Settings for odd setups: `PROMPTER_REMOTE_PORT` (page, default 4848),
`PROMPTER_REMOTE_LAN_PORT` (iPad link, default 4849), `PROMPTER_REMOTE_DATA` (data folder),
`PROMPTER_REMOTE_NO_BONJOUR=1` (no advertising, for tests). The wire format is in
`remote/PROTOCOL.md`.

## Development

| Command | What it does |
|---|---|
| `Scripts/test.sh` | Unit tests for the pure logic in `Core/` (aligner, tokenizer, speed maths). Runs with Command Line Tools. |
| `Scripts/typecheck.sh` | Typechecks every app source without Xcode (compiles for Mac Catalyst). |
| `Scripts/qa-synthetic-audio.sh [script.txt]` | Speaks a script with `say`, runs Apple's on-device recogniser and the aligner over it, checks the cursor reaches the end. |
| `Scripts/trace-check.py TRACE.csv` | Judges a frame trace for smooth scrolling (gaps between frames, backward steps, jumps, stalls). The app writes one to Documents/frame-trace.csv when launched with `-frameTrace`; `-demoSpeech` and `-demoPause N` stand in for a voice. |
| `node --test "remote/test/*.test.mjs"` | Mac remote tests: proofs, framing, the page guard, pairing, reconnects, the command line. |
| `Scripts/build.sh sim` / `device` | xcodebuild for the Simulator (signed to run locally, so the Keychain works) or a signed device build. |
| `Scripts/install-device.sh ipad` / `iphone` | Build, install and launch on the connected iPad or iPhone. |
| `swift Scripts/make-icon.swift <png>` | Regenerates the app icon. |

Layout:

- `Prompter/` — the app (synchronized folder in `Prompter.xcodeproj`: new files join the target automatically).
  - `App/` model, settings, small helpers. `Capture/` camera, microphone, recording.
    `Speech/` recogniser. `Prompter/` scrolling text view and engine. `UI/` screens.
    `Remote/` the iPad side of the Mac remote (Bonjour, pairing, commands, reports).
- `remote/` — the Mac remote: `server.mjs` (no dependencies), the page in `public/`,
  `PROTOCOL.md`, and node tests in `test/`.
- `Core/Sources/PrompterCore/` — pure Swift shared by the app and the tests. `Tokenizer`,
  `Aligner` and `MarkdownStrip` come from Notch Reader; `reconcileCompounds` in the aligner
  is new here (joins "chat GPT" to "ChatGPT", splits "nontechnical" to "non technical").
- `mac/` — Prompter Remote, the Mac app around the remote (Swift package; `Scripts/test-mac.sh`).
- `QA/` — a sample script for the synthetic audio check.

## License

MIT, see `LICENSE`. Open Sans is © The Open Sans Project Authors, SIL Open Font License (`Prompter/Resources/Fonts/OFL.txt`).
