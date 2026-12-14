<div align="center">
  <img src=".github/icon.png" width="128" alt="FastScreen app icon">
  <h1>FastScreen</h1>
  <p>An open source VNC client for iPhone that works with macOS Screen Sharing. If all you need is an iPhone and a computer on the same network, it's an alternative to Screens 5. Log in with a user account from the Mac, then control it with touch, a trackpad mode or the keyboard.<br>
  Written in Swift, with its own RFB implementation and a Metal renderer.</p>
</div>

<p align="center">
  <img src=".github/home.png" width="270" alt="The list of saved computers">
  &nbsp;
  <img src=".github/shortcuts.png" width="270" alt="Mac shortcuts during a session">
</p>
<p align="center">
  <img src=".github/session.png" width="600" alt="A Linux desktop in landscape">
</p>

## An open source alternative to Screens 5

[Screens 5](https://edovia.com/en/screens/) by Edovia is a VNC client for iPhone, iPad, Mac and Apple Vision Pro, sold as a subscription or a lifetime purchase. FastScreen does a smaller job: it lets an iPhone control a Mac or a VNC server on the same network. It costs $4.99 once on the App Store, and anyone can read the code or build it for free.

| | FastScreen | Screens 5 |
|---|---|---|
| Price | $4.99 once, or free to build | [Subscription or lifetime purchase](https://help.edovia.com/en/screens-5/faq/s5-pricing) |
| Runs on | iPhone | iPhone, iPad, Mac and Apple Vision Pro |
| Away from home | Through your own VPN | Screens Connect, with a free account, or Tailscale |
| File transfer | No | Yes, with a Mac |
| Curtain mode | No | Yes, with a Mac |
| Copy on the Mac, paste on the iPhone | No, Screen Sharing ignores the VNC clipboard | Text, images and links |
| SSH tunnel | No | Yes |

If you need anything FastScreen marks as No, Screens 5 is the better app. FastScreen has no accounts or analytics and connects straight to your computer, and the code is here for you to check.

## What it does

- **Mac logins.** FastScreen speaks Apple Remote Desktop authentication, which is what Screen Sharing uses for a user name and password. Servers with a VNC password or no password work too; TigerVNC and x11vnc are tested.
- **Finds computers on your network.** Macs with Screen Sharing on, and VNC servers that announce themselves over Bonjour, show up under On This Network. Each saved computer keeps a screenshot of its last session.
- **Quick Connect.** Type an address, or pick a computer found on the network, and connect once without saving it.
- **Touch or trackpad.** In touch mode a tap clicks where your finger lands. Trackpad mode moves the pointer like a laptop trackpad, with acceleration.
- **Keyboard.** A bar above the iOS keyboard adds the keys it lacks: ⌃ ⌥ ⌘ ⇧, Esc, Tab, arrows, Home, End, Page Up, Page Down and F1 to F12. A modifier you tap applies to the next key. Hardware keyboards work too, and Command and Option reach the Mac as Command and Option.
- **Shortcuts.** On a Mac, the Shortcuts menu opens Spotlight, Mission Control, the app switcher, Force Quit and Lock Screen. On other computers it has Ctrl-Alt-Delete, Alt-Tab and the Start menu.
- **Clipboard.** Paste types the iPhone clipboard on the remote computer. On a Mac that's the only way in, because Screen Sharing ignores the VNC clipboard. Text copied on servers that share their clipboard, such as TigerVNC, lands on the iPhone.
- **Quality.** Automatic uses Tight with JPEG, Best uses lossless ZRLE, and Data Saver drops to 16-bit color and heavier JPEG compression.
- **Privacy.** Passwords live in the Keychain on this device only, without iCloud sync. Face ID can lock the app, and View Only blocks all input.

The interface is in English and Brazilian Portuguese.

## Gestures

| Gesture | Touch mode | Trackpad mode |
|---|---|---|
| Tap | Click where you tap | Click at the pointer |
| Double tap | Double click | Double click |
| Two-finger tap | Right click | Right click |
| Long press, then drag | Drag | Drag |
| Drag | Pan the zoomed screen | Move the pointer |
| Two-finger drag | Scroll | Scroll |
| Pinch | Zoom | Zoom |

## Connecting to a Mac

1. On the Mac, open System Settings › General › Sharing and turn on Screen Sharing.
2. The Mac shows up in FastScreen under On This Network. Tap it and log in with a user account from that Mac.

You can also tap + and type the Mac's address, either an IP or `name.local`. The port defaults to 5900. To reach a computer outside your network you need a VPN, because FastScreen has no relay.

## Build

You need iOS 26 or later on the iPhone, and Xcode 26 or later plus [XcodeGen](https://github.com/yonaskolb/XcodeGen) on the Mac.

```sh
brew install xcodegen
xcodegen generate
open FastScreen.xcodeproj
```

XcodeGen builds `FastScreen.xcodeproj` from `project.yml`, so the project file isn't checked in. To sign with another Apple developer account, change `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml`.

## Layout

| Path | What's in it |
|---|---|
| `App/` | The SwiftUI app: computer list, editor, session screen, Metal renderer, touch and keyboard input |
| `Packages/RFBKit/` | The RFB protocol: handshake, authentication, decoders and the session. It doesn't depend on UIKit |
| `Packages/RFBKit/Sources/rfbprobe/` | Command-line client that connects, saves the screen as a PNG and prints what the server sent |
| `Scripts/test-server/` | Docker image with an XFCE desktop behind TigerVNC and x11vnc |
| `Scripts/fake-mac-server.py` | Server that greets like macOS Screen Sharing, needs no login and prints every key and click |
| `Scripts/make-app-icon.swift` | Draws the app icon |
| `Scripts/site-shots/` | Screenshots and the Blender spec behind the 3D iPhones on the landing page |
| `site/` | The landing page: static HTML, CSS and JS, with no build step |

## Tests

```sh
cd Packages/RFBKit
swift test
```

The tests cover the handshake (with a stand-in for macOS Screen Sharing that uses its real 4096-bit Diffie-Hellman group), the crypto, checked against vectors made with Python and OpenSSL, and every decoder. `Scripts/generate-test-vectors.py` in the package regenerates the vectors. It reads the Diffie-Hellman group from the Mac's own Screen Sharing without logging in.

Decode speed on a 2880x1800 frame:

```sh
RFBKIT_BENCHMARK=1 swift test -c release --filter Performance
```

On an M5 Pro, a ZRLE frame takes about 5 ms and a Raw frame about 19 ms.

### Real servers

```sh
docker build -t fastscreen-test-server Scripts/test-server
docker run -d --name fastscreen-test -p 5901-5903:5901-5903 fastscreen-test-server
```

| Port | Server | Password |
|---|---|---|
| 5901 | TigerVNC | `testpass` |
| 5902 | x11vnc | `testpass` |
| 5903 | x11vnc | none |

`rfbprobe` connects to any of them and saves the screen:

```sh
cd Packages/RFBKit
RFB_PASSWORD=testpass swift run rfbprobe --host 127.0.0.1 --port 5901 --out screen.png
```

On a Mac with Screen Sharing on, `swift run rfbprobe --host <name>.local --user <account> --ask-password` logs in with that account and prompts for the password.

`python3 Scripts/fake-mac-server.py` starts a server on port 5910 that greets like macOS Screen Sharing and prints every key and click it gets. It checks the Mac key mapping without a real login.

## Status

Tested on an iPhone 15 Pro Max against Screen Sharing on a MacBook Pro with macOS 27.2, and in the iOS Simulator against TigerVNC, x11vnc and the fake Mac server. The test suite also runs the handshake against a stand-in for Screen Sharing.

## Contributing

Bug reports and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first: it explains how your code ends up in the App Store version.

## License

Copyright © 2026 Eduardo Borges

FastScreen is free software under the [GNU General Public License v3.0](LICENSE). You can use, study, change and share it. If you distribute a changed version, you have to publish its source under the same license.

The App Store version is built from this repository. If you publish a fork, give it its own name, icon and bundle ID.

Screens is a product of Edovia, and Mac, macOS and iPhone are trademarks of Apple Inc. FastScreen isn't affiliated with either company.

The landing page uses the Geist font, licensed under the [SIL Open Font License](site/fonts/OFL.txt).
