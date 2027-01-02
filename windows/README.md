# Palmpad for Windows (first version)

Use your iPhone as a trackpad, keyboard and media remote for a Windows PC on the same Wi-Fi.

## Run

1. Use the `Palmpad.exe` in this folder, or run `build.cmd`. It uses the C# compiler that ships with Windows and writes `build\Palmpad.exe`.
2. Open `Palmpad.exe`. If Windows Firewall asks, allow it on private networks.
3. Scan the QR code with the iPhone camera.

Closing the window keeps it running near the clock. Right-click the icon there to quit.

## What works

Trackpad and gestures, typing, shortcuts (Cmd becomes Ctrl), media keys, browser tabs and virtual desktops,
Task View, open apps and any Start menu app, volume, laptop screen brightness, keep awake, sleep displays, lock. The Keyboard tab has a button for Windows voice typing (PC microphone).
Hold Chrome or Edge in the Apps tab for its buttons (search, back, forward, reload, tabs, Incognito or InPrivate) and your open tabs.

Palmpad checks GitHub for a newer release when it starts and every six hours. When there is one, a round download button appears in its window; clicking it downloads the new `Palmpad.exe`, checks it against the release, and restarts.

On every other screen, a floating button (or a diagonal swipe up) opens a pop-up trackpad; the cross or a quick diagonal swipe down closes it. Both trackpads have a bar that types into whatever field is focused on the computer, with an Enter button. The screen button on the Trackpad tab shows the PC's screen on the phone. Tap it to click there.

## Not yet

App pages for Claude, ChatGPT and VS Code, Wi-Fi, Bluetooth, dark mode,
Night Light, external monitor brightness.
The window uses Figtree if `fonts\Figtree-{Medium,SemiBold,Bold,ExtraBold}.ttf` are there when you build.

## Good to know

- Windows blocks input to apps running as administrator unless Palmpad also runs as administrator.
- The QR code holds the PC's name (`name.local`), so a new IP address doesn't matter. If your phone can't find the PC that way, right-click the icon near the clock and choose **Use the IP address**.
- As in the Mac version, the connection is plain HTTP, so typed text is not encrypted on the Wi-Fi.
- The page comes from `..\web\index.html`; the wording and hidden features are adjusted in `Palmpad.cs`.

Figtree is Copyright 2022 The Figtree Project Authors, under the SIL Open Font License; see `..\web\THIRD-PARTY.txt`.
