<p align="center">
  <img src="docs/assets/logo.svg" alt="Tsuzuri logo" width="160">
</p>

<h1 align="center">Tsuzuri 綴り</h1>

<p align="center">
  <em>Read, understand and bind the comics and books you own.</em><br>
  iPhone · iPad · Mac
</p>

---

## About

**Tsuzuri** (綴り) is Japanese for *binding pages together*, and also for *composing writing*. The app does both.

It is a native SwiftUI app for iPhone, iPad and Mac for reading, translating, narrating and editing the comics and books you already own. It starts as a **Panel Reader** for raw Japanese manga, then grows into a full **EPUB reader and editor** in the spirit of Calibre, written from scratch for Apple platforms.

The logo shows *yotsume toji* (四つ目綴じ), the traditional Japanese four-hole stab binding. The book is bound on the right because Japanese books are read right to left.

## Principles

- **Your content, your devices.** No built-in stores, catalogues or manga sources. You import files you own.
- **On-device first.** Import, Library, editing, horizontal OCR, Apple Translation and Read-aloud are free and run locally.
- **Cloud only when the device can't do the job, and always paid.** Vertical-text OCR and AI Renders go through our backend; we never subsidise AI use.
- **Private by design.** Page content lives only on your devices and in your iCloud. The backend keeps your Apple account ID, entitlement and usage, nothing else.
- **No Calibre or GPL code.** Every feature is built from scratch; dependencies are permissively licensed only.

## Features

### R1 · Panel Reader (launch)

- **Import** CBZ, ZIP, image folders, PDF and EPUB into a single **Library** of comics and books.
- **Comic structure editing:** split, merge and reorder Chapters, Pages and Panels, with undo.
- **Automatic Panel detection,** including borderless, slanted and two-Page Panels, with manual adjustment.
- **OCR and translation:** horizontal text on device; vertical Japanese text via paid cloud OCR; translation via Apple Translation.
- **Read-aloud:** live on-device speech of each Panel's Lines.
- **Player:** step through a Chapter Panel by Panel in reading order.
- **Reading modes:**
  - *Story mode*: target-language narration and subtitles.
  - *Learn mode*: source-language narration with furigana and translated subtitles.
- **Cast:** tag Characters so they look and sound the same across Renders.
- **Renders:** optional, paid, AI-acted videos of 1–10 consecutive Panels, watched only in the app and backed up to your iCloud.
- **iCloud sync** across all your devices.

### Roadmap

| Phase | Name | Highlights |
|---|---|---|
| R1.1 | Learner Tools | Tap-to-lookup dictionary, saved words, Anki export |
| R1.5 | Metadata Editor Lite | Edit EPUB title, author, series and cover; send to Apple Books |
| R2 | EPUB Reader + Read-aloud | Reflowable EPUB reading with Read-aloud and highlighting |
| R3 | Full Metadata Editor | All OPF metadata, web metadata lookup, bulk edit |
| R4 | Conversion | CBZ/CBR, DOCX, TXT/HTML/Markdown, text PDF, FB2, DRM-free MOBI/AZW3 → EPUB |
| R5 | Content Editor | HTML/CSS and table of contents editing, regex find/replace, book checker (iPad and Mac) |

Source language is Japanese at launch, with Korean and Chinese to follow. Target and UI language is English at launch.

## Requirements

- iOS / iPadOS 18 or later
- macOS 15 or later

## Project docs

- [`CONTEXT.md`](CONTEXT.md): domain glossary. Use these terms in code and UI.
- [`specs/00-overview.md`](specs/00-overview.md): product, phases, architecture and module map.
- [`docs/adr/`](docs/adr/): architecture decision records.
- [`docs/agents/autonomous-runs.md`](docs/agents/autonomous-runs.md): how agents take an issue to merged on their own.

## Development

One Swift package per module under [`Packages/`](Packages/) (ADR 0002). Run every package's tests, or one:

```bash
scripts/test.sh
scripts/test.sh ComicStructure
```

Works with Xcode or with the Command Line Tools alone (which skip the app's tests).

The iOS app (iPhone and iPad) lives in [`Apps/iOS/`](Apps/iOS/): open `Tsuzuri.xcodeproj` in Xcode, or build it for the Simulator, unsigned, with `scripts/build-app.sh`. Its logic tests run on macOS as part of `scripts/test.sh` (or `scripts/test.sh App`). The bundle ID is the `TSUZURI_BUNDLE_ID` build setting; the iCloud container is `iCloud.<bundle ID>`.

Before leaving an agent to work alone on a Mac, run `scripts/preflight.sh`. It checks Xcode, the simulators, signing, push access, `gh`, disk space, power and whether anything waits on 1Password, and says how to fix what fails.

Releases go to TestFlight through a manually started GitHub Actions workflow on `main`; the one-time Apple and GitHub setup is in [`docs/release/testflight-checklist.md`](docs/release/testflight-checklist.md).

Shared fixtures live in [`Fixtures/golden/`](Fixtures/golden/); security controls in [`security/`](security/).

The `Archive` package vendors libarchive's C source, reproduced by `scripts/vendor-libarchive.sh`. Third-party licences are in [`THIRD_PARTY_LICENSES`](THIRD_PARTY_LICENSES).

## Status

Pre-alpha, not on TestFlight yet. Milestones are in [`specs/00-overview.md`](specs/00-overview.md) §9.

- **M1 Foundations:** built. Open: the first TestFlight build, and sync proven between two real devices.
- **M2 EPUB core, Library and metadata:** built.
- **M3 Content editor (iPad):** built. Open: proof of its exit criteria.
- **M4 EPUB reader and Read-aloud:** specified, not started.
