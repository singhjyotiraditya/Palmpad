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
<img src="docs/air-mouse.png" width="24%" alt="Air mouse: hold the pad and turn the phone">
</p>

*Screens shown with sample data.*

- **Trackpad** with adjustable pointer speed, and an optional screen preview you can tap
- **Air mouse**: hold the pad and turn your phone to move the pointer. iPhones only share motion with secure pages, so this needs a one-time setup: Palmpad makes its own certificate on your Mac, and you install it on the iPhone from the air mouse button. The certificate can only vouch for names ending in .local, so it can't be used to stand in for real websites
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

## Security

The phone must know the pairing code from the QR to connect, and screen preview pictures and VS Code commands are encrypted. On the plain page, everything else, including typed text, is sent over plain HTTP, so use it only on a Wi-Fi network you trust and avoid typing passwords with it.

Once you set up the air mouse, use the secure page it opens: there everything is sent over HTTPS. Its certificate is made on your Mac and never leaves it; the iPhone only gets the part that lets it check the Mac. That certificate can only vouch for names ending in .local and never for an IP address, so it can't be used to impersonate real websites. To undo it, remove the Palmpad profile on the iPhone under Settings → General → VPN & Device Management.

## Build from source

```sh
./build.sh
```

Needs the Xcode command line tools. The app is written to `build/`.

## License

[MIT](LICENSE). The bundled Hugeicons icons and Figtree font keep their own licences, in [THIRD-PARTY.txt](web/THIRD-PARTY.txt).
