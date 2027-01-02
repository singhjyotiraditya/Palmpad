<h1 align="center">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/logo-dark.svg">
<img src="docs/logo-light.svg" width="420" alt="Palmpad">
</picture>
</h1>

**A completely free, open source alternative to Remote Mouse.** Use your iPhone as a trackpad, keyboard and media remote for your Mac or Windows PC, over your own Wi-Fi. A small app runs on the computer; the iPhone just opens a web page, so there is nothing to install on the phone.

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
</p>

*Screens from the Mac version, shown with sample data.*

## Features on the Mac

- **Trackpad** with adjustable pointer and scroll speed, and an optional screen preview you can tap. Taps and remote buttons give a small tick on iOS 18 and later; the two-finger right click and letting go of a drag only tick up to iOS 26.4
- **Apps**: switch between open apps, browser tabs and desktops, or tap + to open any app on your Mac
- **App pages**: hold Chrome, Claude or ChatGPT to search, switch tabs or ask a question
- **VS Code**: hold it to switch between open projects, open a recent one, close one, and run commands in each project's terminals. This needs a small helper in VS Code, which you can add from the phone; it only talks to Palmpad on your Mac, and commands and their output are encrypted
- **Media**: play/pause, volume and video site shortcuts
- **Keyboard**: type from the iPhone, with common shortcuts
- **Controls**: Wi-Fi, Bluetooth, dark mode, Night Shift and keep awake; volume and where sound plays; brightness for each screen; sleep the displays or lock the Mac. Screens that the Mac can't set the brightness of are dimmed by Palmpad instead. Wi-Fi can only be turned off from the phone when the phone doesn't reach the Mac through it

## Windows (early version)

Works: the trackpad with screen preview, keyboard, media keys, open apps and the app launcher, volume, laptop screen brightness, keep awake, sleep the displays and lock. Hold Chrome or Microsoft Edge for search, navigation, open tabs and one-tap video sites. On every other screen, a floating button (or a diagonal swipe up) opens a pop-up trackpad; the cross or a quick diagonal swipe down closes it. Both trackpads have a bar that types into whatever field is focused on the computer, with an Enter button. The Keyboard tab can also start Windows voice typing, which listens through the PC's microphone.

Not yet on Windows: the Claude, ChatGPT and VS Code pages, Wi-Fi, Bluetooth, dark mode, Night Light and external monitor brightness. More in [windows/README.md](windows/README.md).

## Requirements

An iPhone on the same Wi-Fi as either a Mac with Apple silicon running macOS 14 or later, or a Windows PC (tested on Windows 11).

## Install on a Mac

1. Download the `.dmg` from the latest release, open it and drag **Palmpad** to Applications.
2. Open it. The app is not notarized by Apple, so macOS blocks it the first time: go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Allow it under **Privacy & Security → Accessibility**. Screen Recording is only needed for the screen preview. macOS asks about Bluetooth and System Events the first time you use those controls.
4. Scan the QR code with your iPhone camera. Add the page to your Home Screen to open it like an app.

## Install on Windows

1. Download `Palmpad.exe` from the latest release and open it. It is not signed, so Windows may warn you: choose **More info**, then **Run anyway**.
2. If Windows Firewall asks, allow it on **private** networks.
3. Scan the QR code with your iPhone camera and add the page to your Home Screen. The code uses your PC's name, so a new IP address doesn't matter. If the phone can't connect, right-click the Palmpad icon near the clock and choose **Use the IP address**.

## Updating from 1.3 or 1.4

Quit Palmpad on your Mac and replace the app with the latest version. The air mouse and the secure HTTPS page it needed are gone. If your Home Screen icon opens an `https://` address, it no longer connects: delete it, scan the QR code again and add that page to your Home Screen. If you installed the Palmpad profile on your iPhone, you can remove it under **Settings → General → VPN & Device Management**.

## Security

The phone must know the pairing code from the QR to connect, and screen preview pictures and VS Code commands are encrypted. Everything else, including typed text, is sent over plain HTTP, so use it only on a Wi-Fi network you trust and avoid typing passwords with it.

## Build from source

```sh
./build.sh
./dmg.sh    # optional: the installer disk image
```

On a Mac this needs the Xcode command line tools. The app is written to `build/` and the disk image to `dist/`. `dmg.sh` has the Finder lay out the installer window, so macOS may ask once to let your terminal control it.

On Windows, run `windows\build.cmd`. It uses the C# compiler that ships with Windows and writes `windows\build\Palmpad.exe`.

## License

[MIT](LICENSE). The bundled Hugeicons icons and Figtree font keep their own licences, in [THIRD-PARTY.txt](web/THIRD-PARTY.txt).
