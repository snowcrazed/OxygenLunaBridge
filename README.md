# LUNA Oxygen Pro Mini Bridge

LUNA Oxygen Bridge is a macOS CoreMIDI background service for the M-Audio Oxygen Pro Mini, tested with UAD LUNA 3.1.2. It runs at login as a single background executable and stays available across LUNA sessions. This is an independent project and is unaffiliated with Universal Audio or M-Audio.

**[Download the latest installer](https://github.com/snowcrazed/OxygenLunaBridge/releases/latest/download/LUNA.Oxygen.Bridge.pkg)** for Intel and Apple silicon Macs running macOS 12 Monterey or later.

## Quick Start

1. Open the downloaded `.pkg` while signed in to the Mac account you use for LUNA. Install it on the startup disk. Installer puts the bridge in Applications, starts it, and enables it at login.

   If macOS blocks the unsigned installer, click **Done**, then go to **System Settings → Privacy & Security** and choose **Open Anyway** for the package. On macOS Monterey, look under **System Preferences → Security & Privacy → General**. [Apple’s instructions](https://support.apple.com/en-us/102445)
2. Connect the Oxygen Pro Mini and select **`Studio1`** in its DAW mode.
3. In LUNA, open **Settings → Controllers**. In the same MIDI Control Surface row, set **Input Device** to `Oxygen Pro Mini LUNA In`, set **Output Device** to `Oxygen Pro Mini LUNA Out`, and tick **On**.

If LUNA was already open and the bridge ports don’t appear, reopen LUNA and check again.

For instrument tracks, choose `Oxygen Pro Mini USB MIDI` to keep transport messages out of the instrument.

## MIDI routing

The bridge creates two virtual endpoints:

- `Oxygen Pro Mini LUNA In`: select this as LUNA's Mackie Control input.
- `Oxygen Pro Mini LUNA Out`: select this as LUNA's Mackie Control output.

The bridge assigns fixed CoreMIDI identities and endpoint names to both endpoints.

Messages travel through two separate one-way paths:

1. Oxygen hardware source → bridge → `Oxygen Pro Mini LUNA In` → LUNA
2. LUNA → `Oxygen Pro Mini LUNA Out` → bridge → Oxygen hardware destination

This topology avoids MIDI feedback loops. At the start of every fader movement, the bridge sends the corresponding touch-on message immediately before the first pitch-bend message:

| Fader | First pitch-bend status | Injected touch |
| --- | --- | --- |
| 1 | `E0` | `90 68 7F` |
| 2 | `E1` | `90 69 7F` |
| 3 | `E2` | `90 6A 7F` |
| 4 | `E3` | `90 6B 7F` |

After 300 milliseconds with no further pitch-bend message from that fader, the bridge sends the matching MCU release (`90 68 00` through `90 6B 00`). A later movement starts a new gesture and receives a fresh touch-on first. This needs no project-open detection or manual arming: whenever LUNA is ready to receive a fader movement, the required touch message is directly in front of it. The bridge forwards the original hardware messages unchanged. On the return path, it omits per-track record-arm LED messages because the Oxygen can echo them back into LUNA. Track record-arm buttons still work, and LUNA shows the arm state.

The virtual endpoints use stable CoreMIDI IDs so LUNA recognizes them across launches. A process lock and an existing-endpoint check prevent two bridge copies—including an older build—from creating duplicate routes.

## Build

Install Apple's developer tools with Swift 6 or later. From the repository root, run:

```sh
./scripts/build.sh
```

The build produces `LUNA Oxygen Bridge.pkg` directly in `outputs/LUNA Oxygen Bridge`. The app is ad-hoc signed. The Installer package is unsigned and the release is not notarized.

The per-user LaunchAgent starts the bridge at login and restarts it after exit, including when the controller is unplugged and reconnected. The bridge logs to `/tmp/LUNA Oxygen Bridge Daemon.log`.

## Uninstall

To disable automatic startup and stop the bridge, Control-click **LUNA Oxygen Bridge** in Applications and choose **Show Package Contents**. In `Contents/Resources`, run `Remove Start at Login.command`. To remove the app as well, move it from Applications to the Trash.

## Test

Run `swift test` to check MCU touch tracking. To verify MIDI routing on your Mac:

1. Open a project, then move hardware faders 1–4 one at a time.
2. Pause for at least 300 milliseconds, then move a fader again and confirm it starts another clean gesture.
3. Confirm each LUNA fader responds immediately and continues tracking.
4. Test transport, mute, select, and bank controls.
5. Move a LUNA fader on screen and confirm any supported hardware feedback behaves normally.
6. Quit and reopen LUNA. Confirm the same virtual ports remain available and the controls still work.

For diagnostics, run the installed executable in Terminal:

```sh
"/Applications/LUNA Oxygen Bridge.app/Contents/MacOS/luna-oxygen-bridge" --list
```

For a foreground diagnostic run, stop the LaunchAgent first and pass `--verbose`. Use `--device`, `--source`, or `--destination` to override the default `Oxygen Pro Mini` and `Mackie/HUI` matches.
