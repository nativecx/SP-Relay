# Changelog

## 1.0.4 — 2027-01-02

- Added **F9 → Network** with host-default compatibility status, peer selection and a Missing Mods list. It distinguishes absent, disabled and restart-pending mods, declared version differences, registered-content differences and unknown metadata. Explicit requirements appear separately from advisory inventory differences.
- Added a dismissible Missing Mods notice after a complete Relay handshake. Repeated inventories stay quiet, and lobby departure or host migration resets notification state. Vanilla and older Relay peers remain usable.
- Added **Install All**, individual **Download** actions, a byte-and-mod progress bar and cancellation to Missing Mods. Hosts explicitly choose original ZIPs for active user mods and confirm permission to share them with verified Relay players in the current lobby. Sharing can be stopped and ends on departure or host changes.
- Downloads use bounded transfers into temporary quarantine with size, identity and SHA-256 checks. Clients review downloaded archives and explicitly confirm installation for the next launch. Local **Install ZIP** remains available. Existing copies are preserved, known mismatched versions are refused, and unverifiable versions show a warning. No downloaded scripts execute during review or installation, and the running session is left unchanged.
- Sharing uses temporary copies of explicitly selected original ZIPs. Installed mod folders and settings are never automatically exported. Transfers allow up to 64 archives, 128 MiB per ZIP and 256 MiB per batch, with a separate 256 MiB unpacked batch limit. Cancellation, invalid data, timeouts, disconnects and host changes stop remaining downloads. Checksums do not establish trust, and script source and runtime settings remain unverified.

## 1.0.3 — 2027-01-01

- Added local ZIP import for standalone script mods using `mods/<folder>/mod.json` with one entry or autoload, or `autoload.txt`. Import skips bundled loaders and `override.cfg`, preserves the user mod folder and relocates the mod's own resource path literals.
- Third-party mods are separate downloads and are excluded from release assets. More VIPs 0.1.9, Movement Plus 0.6.6 and the downloaded Spectating Overhaul archive passed combined offline-practice smoke tests. Multiplayer and individual movement and spectator behavior still need gameplay testing. Mod files are not synchronized between players.
- Added next-launch controls for imported mods in F9, the main Mods page and the console. Imported scripts remain loaded until restart, including after native reloads. F12 disables native mods immediately and schedules imported mods to be off at the next launch.
- Added **Skip** and **Restore** in **F9 → Diagnostics** after interrupted startup. Relay can skip a user mod before its script runs and preserves its files and settings.
- Fixed config backup recovery, kept update checks off after a fallback and prevented writes to newer config schemas. Invalid profile entries and duplicate loader hotkeys are handled on load.
- Split debug status, hooks, timers and configuration into core modules while retaining the API 8 entry points.
- Batched configuration saves and menu refreshes during startup. Recovery now updates a small per-launch step file while the main startup marker stays intact.
- Added an optional `-Benchmark` test run for 0, 10, 50 and 100 synthetic user mods, with a median table and JSON samples.

## 1.0.2

- Matched the F9 quick panel to the Standard Procedures settings menu using the game's own theme, panels, buttons and sliders.
- Added **F9 → Performance** to show recent callback timings, slow calls and active timers, hooks and nodes per mod.
- Skipped empty mod tick handlers, removed expired timer lists and reduced repeated camera checks and FPS label updates in Local Freedom.
- Grouped slider, text and color edits into 250 ms saves. Changes apply immediately and pending edits are saved when the panel closes, mods reload or the game exits normally.
- Added **F9 → Diagnostics** with reasons for skipped mods and warnings that allow loading to continue on unknown or unsupported game versions.
- Added local text reports with mod status and error counts. Review mod IDs before sharing a report.
- Added optional GitHub release checks when enabled and at startup. Checks are off by default. The release link opens in your browser on request.
- Moved console commands out of the loader and fixed parsing when a key or topic repeats earlier in a command.

## 1.0.1

- Updated SP Relay for Standard Procedures 1.0.10. The public API remains at 8, and Local Freedom 1.3.0 is still the only bundled mod.
- Setup checks both the game executable and the package version. When Steam replaces a managed 1.0.9 installation with the recognized 1.0.10 build, **Install** archives the verified old backup and record before making the new pair. **Restore game** refuses mismatched files.
- Relay now uses the game's packet receivers and member cleanup so the new host forwarding path works with the loader active.
- Local Freedom keeps menus and lobbies at normal speed, resumes the selected speed in offline levels and resets the slider in online play.

### Game changes relevant to mods

The Windows game packages differ in nine scripts and two scenes. The update adds a host icon to lobby player badges. Failed direct connections can use the host until peers reconnect. Leaving a lobby clears the network pause state. Skeleton updates are slightly less frequent beyond 16 and 32 units.

The game resets speed and audio pitch when entering a lobby or leaving a level. Arrests now require a handcuffs reference, and players cannot uncuff themselves or swap hands mid-throw. Wallet interactions reject non-valuables in the other hand. Wallet and duffel cash interactions now impose input delays of 1.0 and 0.8 seconds respectively.

Mods that call the old Human methods `RPC_loot` or `RPC_toggle_flashlight` should be updated. Both methods were removed in 1.0.10. Relay itself calls neither.

## 1.0.0

- Prepared the API 8 loader as an independent source project targeting Standard Procedures 1.0.9.
- Limited the bundled mod list to Local Freedom 1.3.0. External user mods remain supported.
- Added a Windows installer that patches a local PCK, records hashes and supports restore from a verified backup.
- Added a standalone SP-themed setup app with Steam folder detection, English and Russian controls, and an optional verified GDRE Tools download.
- Simplified the SP Relay setup app to a compact, single-column layout with the original icon.
- Kept character support and multiplayer pack diagnostics in the loader.
- Published a Windows setup executable, a PowerShell installation ZIP and SHA-256 checksums.
- Added standalone bundle checks and disposable integration fixtures for mod interactions and animation playback.
