<p align="center"><img src="Resources/flexi-logo.png" width="420" alt="Flexi"></p>

Flexi turns the MacBook notch into a small control center: your Claude usage limits, CPU load, music, calendar, a file shelf and a mirror. Usage and CPU also show in the menu bar.

<p align="center"><img src="docs/lyrics.png" width="720" alt="The open island, with music, lyrics, Claude usage and CPU"></p>
<p align="center"><img src="docs/cpu.png" width="720" alt="The CPU tab, with the busiest processes"></p>

## Install

1. Download `Flexi.dmg` from the [latest release](../../releases/latest).
2. Open it and drag Flexi into Applications.
3. Open Flexi. It isn't notarized by Apple, so macOS will block it the first time. Go to System Settings > Privacy & Security and click **Open Anyway**.

To start it automatically, add Flexi in System Settings > General > Login Items.

## Requirements

- macOS 14 or later
- [Claude Code](https://claude.com/claude-code), installed and logged in
- Spotify or Apple Music (optional, for the music controls)

## Using Flexi

Hover over the notch to open the island, or swipe down on it with two fingers. Swipe up to close it, or sideways to change the song.

- **Claude usage:** your 5-hour and weekly limits, and when they reset. Orange from 75%, red from 90%.
- **CPU:** the load on the whole Mac. The CPU tab shows the last 3 minutes and the five busiest processes. "Heavy" means a process is using at least one full processor core. If CPU stays above 80% for about 10 seconds, a warning with the busiest process appears in the notch.
- **Music:** artwork, controls and seeking for Spotify and Apple Music.
- **Calendar or lyrics:** use the two buttons on the right of Home to switch. Lyrics follow the song, and clicking a line jumps to it. Calendar and reminders are off until you turn them on.
- **Shelf:** drag files to the notch to keep them handy, then drag them out or AirDrop them. Files stay where they are; the shelf only points to them.
- **Mirror:** a quick look in the camera. Nothing is recorded.
- **Battery:** shows when the charger is connected or the battery is low.
- **Volume and brightness:** can replace the macOS pop-up. Off until you turn it on, and needs the Accessibility permission.

Everything can be changed in **Settings**, from the gear in the island or the menu bar menu.

Percentages in the process list are shares of the whole Mac. Activity Monitor counts per core instead, so its numbers are higher.

## Troubleshooting

| What you see | What to do |
| --- | --- |
| "Claude is limiting usage checks for now" | Nothing. Flexi keeps the last numbers and checks again by itself |
| "Not logged in to Claude Code" | Log in to Claude Code, then choose **Refresh** |
| "Signed out — log in to Claude Code again" | Log in to Claude Code again, then choose **Refresh** |
| Music controls don't work | Allow Flexi to control Spotify or Music in System Settings > Privacy & Security > Automation |
| A permission stopped working after an update | Turn Flexi off and on again in that list in Privacy & Security |

## Uninstall

Choose **Quit Flexi** from the menu, then move Flexi from Applications to the Trash. If you added it to Login Items, remove it there too.

## Privacy

Flexi reads the login Claude Code saved in your Keychain and sends it only to Anthropic, to check your usage. If the login has expired, Flexi renews it and saves it back to the Keychain. Album art is downloaded from Spotify. If you choose lyrics, the title, artist and length of the song are sent to [LRCLIB](https://lrclib.net), a free lyrics database, to find them. Calendar, camera, files and CPU readings stay on your Mac.

The usage endpoint isn't a documented public API, so it may change or stop working.

## Build from source

With Xcode or its command line tools installed:

```sh
./build.sh
```

This creates `build/Flexi.app` and `build/Flexi.dmg`.

Flexi is an independent project, not affiliated with Anthropic or Spotify.

## License

[MIT](LICENSE). You can use, change and share Flexi, as long as you keep the copyright notice.
