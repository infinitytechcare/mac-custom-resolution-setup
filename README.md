# VDisplay

Gives a 1080p external monitor more workspace on an Apple Silicon Mac, such as
"looks like" 2560×1440 or 2240×1260.

macOS on Apple Silicon only offers scaled sizes up to a monitor's native resolution.
Display override files (`/Library/Displays/.../Overrides`) can't go higher on these
Macs either: their larger entries are ignored. VDisplay works around this. It creates
a HiDPI virtual display at the size you pick (for example 2560×1440 with a 5120×2880
backing) and mirrors your monitor to it. macOS lays out windows for the larger size
and scales the picture down to fit the panel. BetterDisplay does the same thing.

A 1080p panel can't show more detail than it has, so you get more workspace, and text
looks a little softer.

## Menu bar app

```sh
./build.sh install      # builds and copies VDisplay.app to /Applications, then opens it
```

The menu bar icon has these items:

- **Turn On / Turn Off**
- **Looks like**: 2560×1440, 2400×1350, 2240×1260 or 2048×1152. You can change it while on.
- **Monitor**: which external monitor to use, if more than one is connected
- **Turn On When Monitor Connects**
- **Open at Login**
- **Quit**: puts the monitor back to normal

If the monitor disconnects, VDisplay turns off by itself.

## Command line

```sh
./build.sh
build/vdisplay list
build/vdisplay run                    # 2560×1440
build/vdisplay run --size 2240x1260 --display 2 --hz 60
```

`run` keeps going until you press Ctrl-C or the monitor disconnects.

## Requirements

- macOS 13 or later. Tested on an M4 Pro MacBook Pro with macOS 26.7.
- Xcode Command Line Tools (`xcode-select --install`). The full Xcode isn't needed.

## Safety

Nothing is written to disk and nothing needs `sudo`. The display changes last only
while VDisplay is running. If it quits, crashes or is force-killed, or you log out,
the monitor goes back to normal.

## Caveats

- It uses CoreGraphics' private `CGVirtualDisplay` API, so a future macOS update could
  break it.
- Builds are signed ad-hoc for local use. Sharing a build with other people would need
  Developer ID signing and notarization.

## Layout

| Path | What it is |
| --- | --- |
| `Shared/CGVirtualDisplay.h` | Declarations for the private virtual display API |
| `Shared/VirtualScreen.swift` | Creates the virtual display, mirrors the monitor, restores it |
| `App/` | The menu bar app (`main.swift`, `Info.plist`) |
| `CLI/main.swift` | The `vdisplay` command |
| `build.sh` | Builds both into `build/` |
