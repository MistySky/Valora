# Valora

Swift 6 / macOS 27 migration of the archived Alcove experience, with a personal
lyrics feature.

- Minimum system: macOS 27.0
- Swift language mode: 6 (`swift-tools-version: 6.4`)
- Repo layout: `ReferenceCore` (pure logic), `NativeBridge` (Objective-C: Space
  migration and lock/device plumbing), `Valora` (AppKit/SwiftUI app)
- Media source: the system Now Playing session only, read through the bundled
  adapter. No per-player branches.
- The arm64 DMG uses the `Valora Self-Signed` identity and is distributed without Apple notarization. Download the DMG and its checksums from the [Valora 2.0.5 release](https://github.com/MistySky/Valora/releases/tag/v2.0.5).
- Lyrics now keep their place when the system assigns a new item identifier during the same song. Word highlighting continues at playback speed through an isolated, one-second-late progress report.
- The AirPods connection indicator uses earbud readings when they arrive. AirPods Max uses its whole-device battery level.
- Includes the accepted notch input ownership fix and restoration of calendar/menu-bar item visibility after relaunch.

## Scope

### 2.0.5

When lyrics are enabled, Valora checks the local cache and searches QQ Music first. A failed request moves straight to the next source without retrying. If word timing is missing, Valora tries LRCLIB, Kugou and NetEase Cloud Music in order. If timed lines are already available, Valora skips the line-only Kugou lookup. These lookups send the title and artist to the queried services. Kugou also receives the track duration when available. Valora uses anonymous requests without account cookies.

Timed lines can appear while the search for word timing continues. Some sources time whole phrases. Valora uses the supplied timestamps and keeps line timing when no better match is available. Changing tracks cancels pending lookups.

### 2.0.4

When desktop lyrics are enabled, the player keeps the lyric row in place while a song is active. A centered music note fills the space during loading, when lyrics are unavailable and between lines. The menu bar calendar opens on today's date and month each time.

### 2.0.3

Valora pairs the 小听 · 白橙 app icon with the 小听 · 微倾 menu bar icon. App behavior is unchanged from 2.0.2.

### 2.0.2

Valora remembers the display you select in **General → Display on**. When you unplug it, the notch moves to the built-in display, or to the first active display if the lid is closed. Reconnecting the preferred display moves the notch back, even if you restarted Valora while it was disconnected. Selecting another display sets a new preference.

### 2.0.1

Under **Notch** in Settings, **Codex Usage** and **Connectivity** each have one switch. On a display without a physical notch, enabled readings appear as soon as the music wings return to their default shape. The readings stay visible as the pointer enters. The physical camera cutout only affects where the expanded content can be drawn.

With Music enabled, expanding the notch opens the player first. Click to expand, or hover with **General → Expand on hover** enabled when music or monitoring content is available. The bar-chart button to the left of the playback controls opens available readings on either display. It mirrors the audio-output button and uses the album-cover flip inside the player outline. Closing and reopening returns to music. With Music disabled, expanding opens the monitor directly. A physical notch can request its first Codex reading as it opens.

The music switch controls playback monitoring and audio-output polling. Codex and headphone battery readings have their own switches and remain available with music off. Disabling Codex stops its reads and refresh timer. Disabling Connectivity stops Bluetooth device polling and connection listeners.

The headphone row keeps its place above the Codex rows. On a physical notch it sits below the camera. An unavailable or disabled source leaves its space empty. Earbuds with equal levels share one reading, and the case retains its last nonzero charge. Each Codex window has its own reset date. The reset-card row shows the count and, when the current reading includes one, the earliest future expiry. All three dates align on the right. The menu-bar panel contains the calendar and system-monitor summary.

The compact notch and expanded monitor both show **remaining** quota. In the five-hour and weekly rows, the green portion is available and the grey portion is used. Missing percentages show `—` with an empty grey track.

The monitor uses the full player height, including space for expanded volume controls and lyrics, and shares the available height between the Codex rows. The title stays near the headphone divider, each progress bar stays with its label, and the reset-card row has room above the curved bottom edge.

Locking the session or hiding the desktop notch suspends quota reads. On a physical notch, closing the expanded player also suspends them. Within the same run, reopening can immediately show a successful reading from the past three minutes. From 45 seconds onward it refreshes that reading in place. After a quota reset, card expiry, or the three-minute limit, the next opening waits for a new reading. Turning off Codex Usage clears the saved reading.

### Released features

Music with compact/expanded lyrics, lock-screen music card and lock/unlock
animation, device connectivity switch with automatic 3D artwork, Calmon calendar
and system monitor status items, and notch-only Codex and headphone readings. Downloads, the Chrome bridge and the composite status ring were removed
and are not coming back.

Settings: General, Music, Lock Screen, Connectivity, Codex Usage, Calendar,
System Monitor, About. See `AGENTS.md` for the current per-page contract.

## Branding

- [小听 · 白橙](Resources/AppIcons/Listener/Valora-Listener-Ivory.icns) is the full-color application icon.
- [小听 · 微倾](Resources/MenuBarIcon-Listener/) is a separate 22×18 pt menu bar template.
  macOS tints its 1×, 2× and 3× PNGs to match the menu bar.

## Build

```sh
./scripts/build.sh --output-dir /private/tmp/valora-candidate
```

Use a new or empty directory. Omit `--output-dir` to get a unique folder in
`/private/tmp`. The script prints the final app path. It builds the pinned
MediaRemote adapter and the SwiftPM release executable locally, checks the
inputs and signs with `Valora Self-Signed`. The app and `build-verification.json`
appear together after verification. Existing output is preserved.

The script selects `VALORA_LYRICS_EXPERIMENT=1`, the native lyrics renderer
used in shipped builds. Setting another value stops packaging. The packager
checks the compiled executable and records the renderer, input SHA-256 and
signed executable SHA-256. Plain `swift build` still supports the SwiftUI
comparison configuration.

`scripts/build_number.py` allocates one number after input checks and nested
framework signing. If final signing or publication fails, that number stays
reserved. Manual `--build` overrides are rejected. Building does not install,
launch or publish the app.

## Run

```sh
open /private/tmp/valora-candidate/Valora.app
```

## Development verification

Verification suites, audits and previews are compiled only into debug builds
(`VALORA_DEVELOPMENT`). The release app rejects `--verify*`, `--audit*`,
`--preview*`, `--expand-media` and `--lock-card-preview` before AppKit starts.

```sh
swift build                      # debug, QA entry points available
swift test --filter LaunchPolicyTests
python3 -B scripts/test_package_safety.py  # isolated fixtures and simulated signing
python3 -B scripts/test_package_entry.py
python3 -B scripts/test_build_number.py
```

QA modes use the isolated preference suite `com.wangqing.valora.qa` and never
read normal user preferences. `--lock-card-preview` is a valid isolated preview;
`--expand-media` and `--preview-long-title` require `--preview-music`.

## Docs

- `AGENTS.md` — current contract, boundaries, delivery rules
- `REQUIREMENTS.md` — migration scope
- `docs/CONTINUATION-PLAN.md` — current sequence and pending on-device checks
- `docs/reports/` — per-batch delivery reports
- `docs/verification/` — independent acceptance decisions
- `docs/history/` — archived long-form history
