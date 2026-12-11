# Impromptu

**Capture musical ideas instantly — straight from your MIDI keyboard to a file.**

[한국어 README](README.ko.md)

Impromptu is a lightweight macOS menu bar app that records your MIDI keyboard input and saves it as a standard MIDI file (`.mid`), ready to drag into Logic Pro, Ableton, or any DAW.

---

## Features

- 🗂️ **Recording templates** — Save BPM, time signature, metronome, start mode, soundfont preset, and live score mode together. Set a default template for quick recording.
- 🎹 **Quick recording** — Use the menu bar, a keyboard shortcut, or MIDI Learn triggers. Choose an immediate start or arm recording and start on the first note.
- ⏱️ **Metronome and BPM knob** — In first-note mode, the metronome aligns the take to the start of the bar containing the first note. Adjust BPM before recording with a MIDI controller knob such as the BPM knob on the MPK mini IV.
- 🎚️ **MIDI ports** — See input activity in Settings → MIDI. Enable or disable each port and assign its own start and stop triggers.
- 💾 **Standard MIDI files** — Save as SMF Format 0 at 480 PPQN with time signature metadata. Confirm BPM and time signature when saving, or auto-save with the session settings. Edit both values after saving.
- 🎵 **Soundfonts and playback** — Choose a folder for your SF2 files, select and audition presets in the template editor, and listen back in the app. The built-in macOS DLS sound bank is the default.
- 🎼 **Live score and score export** — Follow your playing in a mini or full live score. Export saved recordings as A4 PDFs with multiple systems and pages, or as MusicXML, from the score viewer.
- 🎶 **Note cleanup** — Snap notes to a rhythmic grid and split them between hands in the score viewer. Cleanup also applies to score exports and leaves the MIDI file intact.
- 🔇 **Menu bar only** — No Dock icon; stays out of your way until you need it

---

## Screenshots

> *Screenshots coming soon*

---

## Requirements

| Item | Requirement |
|---|---|
| macOS | **macOS 14 (Sonoma) or later** |
| Architecture | Universal (Apple Silicon + Intel) |
| Xcode | 15 or later |
| MIDI device | Any class-compliant USB MIDI controller |

---

## Installation

Download the DMG from [GitHub Releases](https://github.com/purecein/impromptu-app/releases), open it, and drag Impromptu into Applications.

---

## Building from Source

### 1. Clone the repository

```bash
git clone https://github.com/purecein/impromptu-app.git
cd impromptu-app
```

### 2. Set up your Apple Developer Team ID

Copy the config template and fill in your own Team ID:

```bash
cp Local.xcconfig.template Local.xcconfig
```

Open `Local.xcconfig` and replace `YOUR_TEAM_ID_HERE` with your Team ID.
You can find your Team ID at [developer.apple.com](https://developer.apple.com) → Account → Membership.

### 3. Build

**In Xcode:** Open `Impromptu.xcodeproj`, select the *Impromptu* scheme, and press `⌘B`.

**Command line (with signing):**

```bash
xcodebuild -scheme Impromptu -configuration Debug build \
  DEVELOPMENT_TEAM=$(grep DEVELOPMENT_TEAM Local.xcconfig | awk -F= '{print $2}' | tr -d ' ')
```

**Command line (without code signing):**

```bash
xcodebuild -scheme Impromptu -configuration Debug build \
  CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
```

### 4. Run tests

```bash
xcodebuild -scheme Impromptu -configuration Debug test \
  CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
```

> **Note:** `Local.xcconfig` is listed in `.gitignore` and will never be committed.

### 5. Install the pre-commit hook (contributors only)

Xcode writes your Team ID back into `project.pbxproj` whenever you change signing settings. The pre-commit hook strips it automatically before every commit so it never reaches the repository.

```bash
cat > .git/hooks/pre-commit << 'EOF'
#!/usr/bin/env bash
PBXPROJ="Impromptu.xcodeproj/project.pbxproj"
if git diff --cached --name-only | grep -q "$PBXPROJ"; then
    if grep -q "DEVELOPMENT_TEAM = [^\"\"]*[^;]" "$PBXPROJ" 2>/dev/null; then
        sed -i '' 's/DEVELOPMENT_TEAM = [^;]*;/DEVELOPMENT_TEAM = "";/g' "$PBXPROJ"
        git add "$PBXPROJ"
        echo "ℹ️  pre-commit: DEVELOPMENT_TEAM stripped from project.pbxproj"
    fi
fi
exit 0
EOF
chmod +x .git/hooks/pre-commit
```

---

## Soundfonts

Impromptu uses the built-in macOS DLS sound bank by default. To use an SF2 soundfont, choose a folder in **Settings → Soundfonts**, download a file from one of the listed sites, then place the `.sf2` file in that folder and click **Rescan**.

| Soundfont | Size | License | Best for |
|---|---|---|---|
| **GeneralUser GS** | ~30 MB | Free, commercial use OK | All 128 GM instruments |
| **Salamander Grand Piano** | ~800 MB | CC BY 3.0 | High-quality piano only |

Choose a soundfont and preset in the template editor. Play your MIDI keyboard to audition the selected preset before saving the template.

---

## MIDI Trigger Setup (MIDI Learn)

Use the input indicators in **Settings → MIDI** to find the port receiving your controller's messages. Each port has its own on/off switch and MIDI Learn assignments.

1. Find your port in **Settings → MIDI**.
2. Click **Learn** next to *Start* or *Stop*.
3. Press the button or key you want to assign. The CC or note number is saved automatically.

To assign a BPM control, click **Learn** next to *BPM knob* for the port and turn the knob. For example, you can assign the MPK mini IV's BPM knob (CC 31).

---

## Architecture

```
CoreMIDI input
    └─▶ MIDIManager          — packet parsing, device hot-plug
           └─▶ AppServices   — routing hub (audio + recording + triggers)
                  ├─▶ AudioEngine        — AVAudioUnitSampler (live + playback)
                  ├─▶ RecordingStore     — session state and SMF saving
                  │      ├─▶ RecordingMIDIInput — triggers and event capture
                  │      └─▶ live score views — note feed rendered by LiveScoreEngine
                  └─▶ MIDIPlayer         — background Task playback scheduler

SMF file
    └─▶ MIDIFileReader       — parse tick events, BPM, time signature, and preset metadata
           └─▶ ScoreRenderer — MIDI ticks → score data
                  ├─▶ ScoreView (WKWebView) — SVG score and PDF rendering
                  └─▶ MusicXMLWriter       — MusicXML export
```

**Key technical decisions:**

- **SMF Format 0** — single-track merge for maximum DAW compatibility
- **480 PPQN** — matches Logic Pro's default grid resolution
- **Dual AVAudioUnitSampler** — separate instances for live input and file playback so playback never disrupts live instrument settings
- **Chord grouping before quantization** — groups simultaneous notes within a 30-tick window in raw tick space; doing this after quantization would break detection since all onsets become multiples of 120 ticks
- **VexFlow 4 UMD bundle** — loaded in `WKWebView`; score JSON is passed as a JavaScript argument

---

## Tech Stack

| Component | Technology |
|---|---|
| Language | Swift 5 |
| UI | SwiftUI (macOS 14+) |
| MIDI I/O | CoreMIDI |
| Audio engine | AVFoundation — `AVAudioUnitSampler` |
| Score rendering | [VexFlow 4](https://www.vexflow.com) + WebKit |
| Persistence | UserDefaults and JSON templates |
| External dependencies | None (no Swift packages) |

---

## Project Structure

```
Impromptu/
├── ImpromptuApp.swift       # @main, MenuBarExtra + Window scenes
├── AppServices.swift        # Global service wiring, MIDI routing
│
├── MIDIEvent.swift          # MIDIEvent enum (noteOn/Off/CC/…)
├── MIDIManager.swift        # CoreMIDI client, packet parsing
├── MIDIFileWriter.swift     # SMF Format 0 binary builder
├── MIDIFileReader.swift     # SMF parser
│
├── AudioEngine.swift        # Dual AVAudioUnitSampler
├── MIDIPlayer.swift         # File playback scheduler
├── SoundFontManager.swift    # SF2 folder scan and preset catalog
├── InstrumentList.swift     # GM instrument catalog
│
├── RecordingStore.swift     # Recording state, file save flow
├── RecordingItem.swift      # Recording item model + metadata
├── TemplateManager.swift    # Recording templates and default selection
├── Metronome.swift          # Audio click scheduling
│
├── ScoreRenderer.swift      # MIDI ticks → VexFlow JSON
├── ScoreView.swift          # WKWebView NSViewRepresentable
├── ScoreWindow.swift        # Per-recording score and export controls
├── LiveScoreEngine.swift    # Live score generation
├── ScoreCleanup.swift       # Grid alignment and hand splitting
├── MusicXMLWriter.swift     # MusicXML export
│
├── StudioView.swift         # Main studio window
├── SettingsView.swift       # Settings (NavigationSplitView)
├── AppMenu.swift            # Menu bar dropdown
├── BPMSaveSheet.swift       # BPM input sheet
└── SettingsStore.swift      # UserDefaults-backed settings
```

---

## License

MIT License — see [LICENSE](LICENSE) for details.

**Third-party:**

- [VexFlow](https://github.com/0xfe/vexflow) — MIT License
- [GeneralUser GS](http://www.schristiancollins.com/generaluser.php) — Free for commercial use (S. Christian Collins)
- [Salamander Grand Piano](https://freepats.zenvoid.org/Piano/acoustic-grand-piano.html) — CC BY 3.0 (Alexander Holm)

---

## Contributing

Bug reports and pull requests are welcome. For major changes, please open an issue first to discuss what you'd like to change.

When building, make sure to create your own `Local.xcconfig` (see [Building from Source](#building-from-source)) — this file is gitignored and must not be committed.

---

*Made by [Hojun Lee](mailto:purecein@gmail.com)*
