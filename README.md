<h1 align="center">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/logo-dark.svg">
<img src="docs/logo-light.svg" width="420" alt="Palmpad">
</picture>
</h1>

**A completely free, open source alternative to Remote Mouse.** Use your iPhone as a trackpad, keyboard and media remote for your Mac, over your own Wi-Fi. A small menu bar app runs on the Mac; the iPhone just opens a web page, so there is nothing to install on the phone.

<p align="center"><img src="docs/demo.gif" width="300" alt="Switching between the Palmpad screens and moving a finger on the trackpad"></p>

<p align="center">
<img src="docs/trackpad.png" width="24%" alt="Trackpad screen">
<img src="docs/apps.png" width="24%" alt="Apps screen">
<img src="docs/media.png" width="24%" alt="Media screen">
<img src="docs/keyboard.png" width="24%" alt="Keyboard screen">
</p>

<p align="center">
<img src="docs/chrome-page.png" width="24%" alt="Chrome page: search, back and forward, and the open tabs">
<img src="docs/vscode-page.png" width="24%" alt="VS Code page: open projects, their terminals and a running command">
<img src="docs/controls.png" width="24%" alt="Controls: Wi-Fi, Bluetooth, dark mode, Night Shift, keep awake, volume and brightness">
<img src="docs/air-mouse.png" width="24%" alt="Air mouse: hold one finger still on the pad and turn the phone">
</p>

*Screens shown with sample data.*

- **Trackpad** with adjustable pointer and scroll speed, and an optional screen preview you can tap. Clicks and remote buttons give a small tick on iOS 17.4 to 26.4; newer versions of iOS block this for web pages
- **Air mouse**: hold one finger still on the pad until the ring fills, then turn your phone to move the pointer. Lift to stop. Moving your finger, tapping and two-finger gestures work as usual, so there is no mode to switch. iPhones only share motion with secure pages: Palmpad opens a trusted HTTPS page for your Mac when your network supports it. If the secure address is unavailable, the air mouse button walks you through installing the local profile on your iPhone
- **Apps**: switch between open apps, browser tabs and desktops, or tap + to open any app on your Mac
- **App pages**: hold Chrome, Claude or ChatGPT to search, switch tabs or ask a question
- **VS Code**: hold it to switch between open projects, open a recent one, close one, and run commands in each project's terminals. This needs a small helper in VS Code, which you can add from the phone; it only talks to Palmpad on your Mac, and commands and their output are encrypted
- **Media**: play/pause, volume and video site shortcuts
- **Keyboard**: type from the iPhone, with common shortcuts
- **Controls**: Wi-Fi, Bluetooth, dark mode, Night Shift and keep awake; volume and where sound plays; brightness for each screen; sleep the displays or lock the Mac. Screens that the Mac can't set the brightness of are dimmed by Palmpad instead. Wi-Fi can only be turned off from the phone when the phone doesn't reach the Mac through it

## Requirements

A Mac with Apple silicon running macOS 14 or later, and an iPhone on the same Wi-Fi.

## Install

1. Download the `.dmg` from the latest release, open it and drag **Palmpad** to Applications.
2. Open it. The app is not notarized by Apple, so macOS blocks it the first time: go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Allow it under **Privacy & Security → Accessibility**. Screen Recording is only needed for the screen preview. macOS asks about Bluetooth and System Events the first time you use those controls.
4. Scan the QR code with your iPhone camera. Add the page to your Home Screen to open it like an app.

## Updating from 1.3

Quit Palmpad on your Mac and replace the app with the latest version. The first HTTPS certificate can take a few minutes. Then open Palmpad on your iPhone:

- **Scanning the QR code in Safari:** When your Mac's HTTPS address is ready, Safari opens it automatically. You can add that page to your Home Screen from the Share menu.
- **Using an old Home Screen icon that opens the plain page:** Tap the air mouse button, then **Open the secure page**. In Safari, tap **Share → Add to Home Screen**. Once the new icon works, delete the old one and set your pointer speed and saved VS Code commands again.
- **Using a secure Home Screen icon you set up with the 1.3 profile:** You can keep using that icon with the profile installed. If you switch to the new HTTPS address, confirm the new icon works before removing the profile under **Settings → General → VPN & Device Management → Palmpad**.

To use the new air mouse, tap the air mouse button once on the secure page and allow motion. After that, hold one finger still on the pad and turn your phone. The button now only turns this on or off.

## Security

The phone must know the pairing code from the QR to connect, and screen preview pictures and VS Code commands are encrypted. On the plain page, everything else, including typed text, is sent over plain HTTP, so use it only on a Wi-Fi network you trust and avoid typing passwords with it.

On the secure page, the iPhone talks directly to the Mac over HTTPS. Palmpad's name service gives the Mac a random hostname that points to its private network address and lets the Mac obtain a Let's Encrypt certificate. The private key stays on the Mac. The hostname appears in public certificate logs. If you use the local profile instead, the Mac makes a certificate authority limited to `.local` hostnames. See [how the name service works](broker/README.md).

## Build from source

```sh
./build.sh
./dmg.sh    # optional: the installer disk image
```

Needs the Xcode command line tools. The app is written to `build/` and the disk image to `dist/`. `dmg.sh` has the Finder lay out the installer window, so macOS may ask once to let your terminal control it.

## License

[MIT](LICENSE). The bundled Hugeicons icons and Figtree font keep their own licences, in [THIRD-PARTY.txt](web/THIRD-PARTY.txt).
