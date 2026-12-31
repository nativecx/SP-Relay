<img src="docs/sp-relay-logo.png" alt="SP Relay logo" width="96" height="96">

# SP Relay

[Download SP Relay](https://github.com/nativecx/SP-Relay/releases/latest) · [Русский](README.ru.md) · [Changes](CHANGELOG.md) · [Contributing](CONTRIBUTING.md)

SP Relay **1.0.1** is an unofficial Windows mod loader for **Standard Procedures 1.0.10** only. It supports user mods and character, item and emote packs.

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

Let Steam finish updating the game to **1.0.10**. Leave the old backup and install record beside the PCK. Close the game, open SP Relay **1.0.1** Setup and select **Install**. If you prefer PowerShell, run the install command below without `-Restore` instead.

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

## Test and package from source

Use the Godot 4.8 stable console executable for offline tests. The last command also needs the game and GDRE. It copies the EXE and PCK into a new temporary folder, runs install and restore checks and compares file hashes.

```powershell
$env:GODOT = 'D:\Tools\Godot\Godot_v4.8-stable_win64_console.exe'
.\scripts\test.ps1
.\scripts\build.ps1
.\tests\installer.ps1 -GameDir $game
```

To test the upgrade path, add `-PreviousPck` with the path to a clean 1.0.9 PCK. Both game packages are tested on temporary copies.

The Windows build uses the .NET Framework compiler and writes `SP-Relay-Setup.exe`, `SP-Relay.zip` and `SHA256SUMS.txt` to `dist/`. Both packages contain the same loader and PowerShell installer. GitHub Actions runs offline checks and tests the packaged installer. Full gameplay checks require a separate test project and disposable profile. The integrated self-test changes settings and creates temporary mods.

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [Security](SECURITY.md)
