<img src="docs/sp-relay-logo.png" alt="SP Relay logo" width="96" height="96">

# SP Relay

[Download SP Relay](https://github.com/nativecx/SP-Relay/releases/latest) · [Русский](README.ru.md) · [Changes](CHANGELOG.md) · [Contributing](CONTRIBUTING.md)

SP Relay **1.0.2** is an unofficial Windows mod loader for **Standard Procedures 1.0.10** only. It supports user mods and character, item and emote packs.

> **AI-assisted project:** all code and most of the documentation in this repository were written by AI under human direction, review and testing.

**SP Studio (WIP)** is a separate project in development. This release excludes Studio and its live bridge.

**Local Freedom 1.3.0** is the only included mod. Press **F9** for settings and **F10** to toggle third person. Try the face camera, field of view, crosshair, damage marker or FPS readout. Menus and lobbies stay at normal speed. Offline levels resume your selected speed. Joining an online lobby resets the slider to 1.0. **F2** opens the console and **F12** disables active mods.

## Install on Windows

1. Close the game and leave several GB free on the game drive. Use your own clean copy of Standard Procedures 1.0.10 and back up your saves separately.
2. Download **SP-Relay-Setup.exe** under **Assets** on the [Releases page](https://github.com/nativecx/SP-Relay/releases/latest). Open it on 64-bit Windows with .NET Framework 4.8. Click **RU** in the title bar to switch to Russian. Check the game folder found through Steam, or browse to **Standard_Procedures.exe**.
3. Click **Install**, review the folder and confirm. Setup can download and verify GDRE Tools 2.7.4 when you approve it. To install offline, browse to a trusted local **gdre_tools.exe** with the rest of its tools folder intact.
4. Launch the game normally. Check **F9** in offline practice. Previously installed user mods can also appear. Review third-party scripts before running them.

Setup verifies the resulting package and keeps the original as `Standard_Procedures.pck.vanilla`. It records SHA-256 hashes in `Standard_Procedures.pck.sp-loader.json` beside the PCK. Keep both files. Reinstalling rebuilds from that backup. Keep the PCK and backup private.

The setup executable is unsigned, so Windows may display a SmartScreen warning. You can build it from source using the instructions below.

## Upgrade from Standard Procedures 1.0.9

Let Steam finish updating the game to **1.0.10**. Leave the old backup and install record beside the PCK. Close the game, open SP Relay **1.0.2** Setup and select **Install**. If you prefer PowerShell, run the install command below without `-Restore` instead.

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

## Quick panel

**F9** uses the game's own theme. Choose **Mods** to change settings, reload a mod or review a ZIP before installation. Your selected mod stays open when you switch tabs.

**Performance** shows recent callback time per frame for each active mod. Relay samples ticks, events, hooks and timers only while this tab is visible. The peak is the busiest frame in the sample. A slow call spent at least 2 ms in one callback, excluding nested callbacks. Rendering and direct Godot callbacks such as `_process` are outside this measurement.

## Diagnostics and updates

Open **F9 → Diagnostics** to see why Relay skipped a mod. If Relay detects an unsupported game version or cannot identify it, it shows a warning and continues loading. Setup still requires Standard Procedures 1.0.10.

### Startup recovery (unreleased)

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
