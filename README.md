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

*Screens shown with sample data.*

- **Trackpad** with adjustable pointer speed, and an optional screen preview you can tap
- **Apps**: switch between open apps, browser tabs and desktops
- **Media**: play/pause, volume and video site shortcuts
- **Keyboard**: type from the iPhone, with common shortcuts

## Requirements

A Mac with Apple silicon running macOS 14 or later, and an iPhone on the same Wi-Fi.

## Install

1. Download the `.dmg` from the latest release, open it and drag **Palmpad** to Applications.
2. Open it. The app is not notarized by Apple, so macOS blocks it the first time: go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Allow it under **Privacy & Security → Accessibility**. Screen Recording is only needed for the screen preview.
4. Scan the QR code with your iPhone camera. Add the page to your Home Screen to open it like an app.

## Security

The phone must know the pairing code from the QR to connect, and screen preview pictures are encrypted. The page itself and your input, including typed text, are sent over plain HTTP, so use it only on a Wi-Fi network you trust and avoid typing passwords with it.

## Build from source

```sh
./build.sh
```

Needs the Xcode command line tools. The app is written to `build/`.

## License

[MIT](LICENSE). The bundled Hugeicons icons and Figtree font keep their own licences, in [THIRD-PARTY.txt](web/THIRD-PARTY.txt).
