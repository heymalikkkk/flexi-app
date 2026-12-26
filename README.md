<p align="center"><img src="Resources/flexi-logo.png" width="420" alt="Flexi"></p>

Flexi shows your Claude usage limits in the macOS menu bar, plus an "island" around the MacBook notch that opens when you hover over it. The island also shows what's playing in Spotify, with play, pause and skip controls.

## Install

1. Download `Flexi.dmg` from the [latest release](../../releases/latest).
2. Open it and drag Flexi into Applications.
3. Open Flexi. It isn't notarized by Apple, so macOS will block it the first time. Go to System Settings > Privacy & Security and click **Open Anyway**.

To start it automatically, add Flexi in System Settings > General > Login Items.

## Requirements

- macOS 14 or later
- [Claude Code](https://claude.com/claude-code), installed and logged in
- Spotify desktop app (optional, for the music controls)

## Using Flexi

- **Menu bar:** shows how much of your 5-hour session limit you've used. It turns orange at 75% and red at 90%.
- **Menu:** click the percentage to see each limit and when it resets. You can also refresh, open the usage page, or turn the island on or off with **Show Notch Island**.
- **Island:** hover over the notch to see your limits and control Spotify. macOS asks for permission to control Spotify the first time.

Usage updates every 3 minutes and when your Mac wakes up.

## Troubleshooting

| What you see | What to do |
| --- | --- |
| "Not logged in to Claude Code" | Log in to Claude Code, then choose **Refresh** |
| "Signed out — log in to Claude Code again" | Log in to Claude Code again, then choose **Refresh** |
| Spotify controls don't work | Allow Flexi to control Spotify in System Settings > Privacy & Security > Automation |

## Uninstall

Choose **Quit Flexi** from the menu, then move Flexi from Applications to the Trash. If you added it to Login Items, remove it there too.

## Privacy

Flexi reads the login Claude Code saved in your Keychain and sends it only to Anthropic, to check your usage. If the login has expired, Flexi renews it and saves it back to the Keychain. Album art is downloaded from Spotify. Nothing is sent anywhere else.

The usage endpoint isn't a documented public API, so it may change or stop working.

## Build from source

With Xcode or its command line tools installed:

```sh
./build.sh
```

This creates `build/Flexi.app` and `build/Flexi.dmg`.

Flexi is an independent project, not affiliated with Anthropic or Spotify.
