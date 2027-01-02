<img src="docs/sp-relay-logo.png" alt="SP Relay logo" width="96" height="96">

# SP Relay

[Download SP Relay](https://github.com/nativecx/SP-Relay/releases/latest) · [Русский](README.ru.md) · [Changes](CHANGELOG.md) · [Contributing](CONTRIBUTING.md)

SP Relay **1.0.4** is an unofficial Windows mod loader for **Standard Procedures 1.0.10** only. It supports user mods and character, item and emote packs.

> **AI-assisted project:** all code and most of the documentation in this repository were written by AI under human direction, review and testing.

**Local Freedom 1.3.0** is the only included mod. Press **F9** for settings and **F10** to toggle third person. Try the face camera, field of view, crosshair, damage marker or FPS readout. Menus and lobbies stay at normal speed. Offline levels resume your selected speed. Joining an online lobby resets the slider to 1.0. **F2** opens the console. **F12** disables native Relay mods immediately and schedules imported mods to be off at the next launch.

## Install on Windows

1. Close the game and leave several GB free on the game drive. Use your own clean copy of Standard Procedures 1.0.10 and back up your saves separately.
2. Download **SP-Relay-Setup.exe** under **Assets** on the [Releases page](https://github.com/nativecx/SP-Relay/releases/latest). Open it on 64-bit Windows with .NET Framework 4.8. Click **RU** in the title bar to switch to Russian. Check the game folder found through Steam, or browse to **Standard_Procedures.exe**.
3. Click **Install**, review the folder and confirm. Setup can download and verify GDRE Tools 2.7.4 when you approve it. To install offline, browse to a trusted local **gdre_tools.exe** with the rest of its tools folder intact.
4. Launch the game normally. Check **F9** in offline practice. Previously installed user mods can also appear. Review third-party scripts before running them.

Setup verifies the resulting package and keeps the original as `Standard_Procedures.pck.vanilla`. It records SHA-256 hashes in `Standard_Procedures.pck.sp-loader.json` beside the PCK. Keep both files. Reinstalling rebuilds from that backup. Keep the PCK and backup private.

The setup executable is unsigned, so Windows may display a SmartScreen warning. You can build it from source using the instructions below.

## Upgrade from Standard Procedures 1.0.9

Let Steam finish updating the game to **1.0.10**. Leave the old backup and install record beside the PCK. Close the game, open SP Relay **1.0.4** Setup and select **Install**. If you prefer PowerShell, run the install command below without `-Restore` instead.

Once Setup verifies the 1.0.9 backup against its record and recognizes a clean 1.0.10 game, it keeps the old pair in a new `SP-Relay-backup-1.0.9-<id>` folder beside the PCK. It creates a fresh backup and record for 1.0.10. Future restores use this new backup.

## Restore the original game

Close the game, run Setup again, select the same folder and click **Restore game**. It works offline and keeps your backup, install record, saves and external mods. Restore stops if the game PCK or backup fails verification against the record. Keep both files and verify the game files in Steam. If Steam updated the game from 1.0.9 to 1.0.10, follow the upgrade steps above.

## Install from PowerShell

Download and extract `SP-Relay.zip` from the release assets. Run these commands from the extracted folder. Obtain GDRE Tools separately and replace both example paths. Use the second installer command only when you want to restore the original game.

```powershell
$game = 'D:\SteamLibrary\steamapps\common\Standard Procedures'
$env:GDRE = 'D:\Tools\GDRE\gdre_tools.exe'
.\installer\Install.ps1 -GameDir $game
.\installer\Install.ps1 -GameDir $game -Restore
```

## User mods

Place trusted scripts or folders with `mod.gd` under `%APPDATA%\Godot\app_userdata\Standard Procedures\mods`. Open the console with **F2** and run `mods reload all` after adding a pack. Configure Local Freedom through **F9**.

The loader mounts `src/mods/` as `res://mods/`. See `mod_base.gd` for the mod interface and `mod_loader.gd` for the API 8 contract.

### Downloaded Nexus mods

Open **F9 → Mods → Install ZIP** and select the original ZIP downloaded from Nexus. Review the detected mod and confirm **Install for next launch**, then restart the game. Use **Next launch** in the mod's Relay page to enable or disable it for the next game session. Configure the mod through its own menus and controls.

The importer accepts one script mod under `mods/<folder>/` with either `mod.json` declaring one `entry` or one `autoloads` item, or an `autoload.txt` declaring one autoload. Imported autoload scripts must extend `Node`. Packages with additional dependencies, multiple mods or custom asset files need further compatibility work.

Third-party mods are separate downloads and are excluded from Relay release assets. The downloaded More VIPs 0.1.9, Movement Plus 0.6.6 and Spectating Overhaul archives passed a combined offline-practice smoke test. Checks covered startup, VIP menu registration and saving, Movement Plus settings, and preservation across native reloads. Individual movement abilities and spectator camera behavior still need gameplay testing. Spectating Overhaul's script identifies itself as 0.4.5, but its archive has no version manifest, so Relay displays **Unknown version**.

Relay stores imported files in the user mods folder above. It adjusts script literals beginning with the mod's own `res://mods/<folder>/` prefix to that user folder. It skips bundled loaders and leaves `override.cfg` untouched. Review third-party scripts before installation. They run with your Windows account's permissions and can affect multiplayer. Multiplayer stability of these imported mods still needs testing.

Imported scripts stay loaded for the current session. Restart to apply enable, disable or reload changes. **F12** queues their shutdown for the next launch, so restart to stop them. Native Relay mods keep their immediate toggles and reloads. Imported autoloads start before native mods are enabled and take precedence if a native mod declares a conflict. Relay leaves that native mod inactive and reports the reason in Diagnostics. Local ZIP import remains available independently of the consent-based host downloads described below. Generic Network extensions containing relative script imports are unsupported.

## Quick panel

**F9** uses the game's own theme. Choose **Mods** to change settings, reload a mod or review a ZIP before installation. Your selected mod stays open when you switch tabs.

**Performance** shows recent callback time per frame for each active mod. Relay samples ticks, events, hooks and timers only while this tab is visible. The peak is the busiest frame in the sample. A slow call spent at least 2 ms in one callback, excluding nested callbacks. Rendering and direct Godot callbacks such as `_process` are outside this measurement.

### Compatibility status and Missing Mods

Open **F9 → Network** to view compatibility status and Missing Mods. It compares your active mods with the lobby host by default. Choose another player to inspect their Relay inventory. Missing, disabled and restart-pending mods appear separately from version and registered-content differences. Locally declared requirements appear in their own section. Client-only mod differences can be optional and do not cause a kick.

A dismissible **Missing Mods** notice appears after a complete handshake when there are actionable differences. It leaves your cursor and gameplay controls unchanged. Press **F9**, then choose **Network**, or click **Review** while your cursor is available. Repeated inventories do not repeat the notice. Leaving the lobby or changing hosts resets notice history. Older Relay versions and vanilla players can have no comparable metadata. Inventories at the 64-mod limit are shown as incomplete.

For an absent user mod, choose **Install ZIP** and select its original archive obtained from the author or your friend. Relay checks the mod ID and rejects a different known declared version. Unknown versions show a warning before confirmation. Installation preserves existing copies and queues the new mod for the next launch. Leave the lobby and restart when ready. This path leaves currently running mods untouched.

The lobby host can choose **Share ZIPs**, select original archives for their active user mods and review the list before choosing **Allow sharing**. Share only files you have permission to redistribute. The original ZIP contents are shared, including any bundled documentation or other files. Relay creates temporary verified copies for this lobby. It never automatically exports installed mod folders or settings. Choose **Stop sharing** at any time. Leaving the lobby or changing hosts ends sharing.

On the host's inventory, choose **Install All** to download every absent user mod, or **Download** for one. Both players need a Relay build supporting host downloads, and the host must have shared each requested archive. The progress bar shows received bytes and completed mods. **Cancel** stops the remaining work and removes temporary downloads. Disabled mods, pending restarts and version differences still need individual review.

Downloaded ZIPs stay in a temporary quarantine folder until you review their IDs, declared versions and SHA-256 checksums and confirm **Install All**. Relay checks the archives without executing their scripts. Installation preserves existing copies and queues new mods for the next launch. It leaves the current session running without reloading mods. Cancelling after some mods have installed keeps those mods queued for the next launch. A failed batch reports any completed installations.

Transfers accept up to 64 archives, 128 MiB per archive and 256 MiB of ZIP data per batch. The unpacked installation batch is also limited to 256 MiB. Invalid data, disconnects, host changes and timeouts stop downloads. **Install ZIP** remains available for an original archive obtained separately from the author or your friend.

Only install scripts you trust. Downloaded scripts run with your Windows account's permissions after restart. Checksums verify received bytes and do not establish safety or identical source on the host. Matching compatibility status covers declared versions and registered items, characters and emotes. Script source and runtime settings remain unverified.

## Diagnostics and updates

Open **F9 → Diagnostics** to see why Relay skipped a mod. If Relay detects an unsupported game version or cannot identify it, it shows a warning and continues loading. Setup still requires Standard Procedures 1.0.10.

### Startup recovery

If startup stops partway through, Relay starts in safe mode next time and skips all user mods for that session. Open **F9 → Diagnostics**. If Relay was loading or enabling a user mod, its ID appears as a clue. The mod may be unrelated to the interruption.

Choose **Skip** and restart to leave that mod out before its script runs. The choice survives reloads and profile changes. Mods that depend on it may also stay inactive. Choose **Restore** in Diagnostics and restart to try it again. Files and settings stay in place. Restart without choosing Skip to retry normally.

To request safe mode manually, add `-- --mod-safe-mode` to Steam launch options for one launch, then remove it. Relay tracks startup only. If it restores settings from a backup, update checks stay off until you enable them again.

### Reports and update checks

**Export diagnostics** saves a text report in `%APPDATA%\Godot\app_userdata\Standard Procedures`. It includes versions, mod IDs and status, and error counts. Review it before sharing. Relay keeps the file local.

**Update checks are off by default.** When you enable them, Relay asks GitHub for the latest release immediately and at each startup. Click the release link to open it in your browser. Downloads and installation are manual.

## Test and package from source

All tests and fixtures live in `tests/` and stay out of the installer. The default command runs offline checks with the Godot 4.8 stable console executable.

```powershell
$env:GODOT = 'D:\Tools\Godot\Godot_v4.8-stable_win64_console.exe'
.\scripts\test.ps1
.\scripts\test.ps1 -Package
.\scripts\test.ps1 -Package -GameDir $game -Gdre $gdre
.\scripts\test.ps1 -Benchmark -GameDir $game -Gdre $gdre
```

- `-Package` builds and smoke-tests the Windows installer. The build uses the .NET Framework compiler and writes `SP-Relay-Setup.exe`, `SP-Relay.zip` and `SHA256SUMS.txt` to `dist/`.
- `-GameDir` adds install, reinstall, restore and gameplay checks. Start Steam, set `$game` to a clean 1.0.10 game folder and `$gdre` to the path to `gdre_tools.exe`. Godot 4.8 runs the gameplay suite headlessly on a temporary copy with a separate profile. The script removes both after the run.
- To check the upgrade path, add `-PreviousPck` with the path to a clean 1.0.9 PCK.
- `-Benchmark` adds three fresh starts each with 0, 10, 50 and 100 synthetic user mods. It prints median loader startup time, Godot memory change and idle and physics callback times, followed by raw JSON. See [the benchmark guide](CONTRIBUTING.md#loader-benchmarks).

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [Security](SECURITY.md)
