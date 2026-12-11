# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [2.0.0] - 2026-12-11

### Added

- Recording templates with BPM, time signature, metronome, start mode, soundfont preset, and live score mode. A default template is available for quick starts.
- First-note recording with a metronome that aligns the take to the bar containing the first note. The metronome has its own volume control.
- MIDI Learn for pre-recording BPM control, including the MPK mini IV BPM knob (CC 31).
- A configurable SF2 folder with rescanning, preset selection and auditioning, and links to soundfont download sites.
- MIDI input indicators and independent settings for each port, including enable/disable, start and stop triggers, and BPM knob assignment.
- Time signature metadata in saved MIDI files and editing of both BPM and time signature after saving.
- Mini and full live score views, MusicXML export from the saved score viewer, and score cleanup with rhythmic grid alignment and hand splitting.

### Changed

- Raised the minimum system version to macOS 14 (Sonoma).
- Moved BPM and instrument setup into recording templates. The Studio shows the selected template and lets you switch templates.
- Made the built-in macOS DLS sound bank the default and replaced in-app soundfont downloads with external links. MIDI metadata now includes the selected soundfont preset.
- The score viewer follows the time signature stored in the MIDI file.
- Score PDFs now lay out multiple systems on portrait A4 pages and paginate as needed.

### Fixed

- MIDI ports with the same final name component are now treated as separate inputs. Disable a duplicate controller port independently to avoid recording the same notes twice.
- Notes that span barlines now show ties in scores and in PDF exports, including across system breaks.

### Known Issues

- Since v1.0, recording simultaneous note input from two MIDI devices while using GeneralUser GS can crash the app. The built-in macOS DLS sound bank is the default in v2.0.
- Retrying a multi-device save after a partial failure can create numbered duplicates of files already saved.

## [1.0.1]

### Added

- English and Korean UI localization, including Korean translations for the 16 instrument categories.

### Changed

- Switched date and duration displays to Foundation formatters.

### Fixed

- Replaced remaining hard-coded UI strings with localization keys.

## [1.0.0]

### Added

- Initial macOS menu bar MIDI recorder with SMF Format 0 saving, MIDI Learn triggers, soundfont playback, and a score viewer with PDF export.

[2.0.0]: https://github.com/purecein/impromptu-app/compare/v1.0.1...2.0.0
[1.0.1]: https://github.com/purecein/impromptu-app/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/purecein/impromptu-app/tree/v1.0.0
