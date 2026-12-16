# Mouse Fixer

A tiny macOS menu bar app that makes a regular mouse behave like on Windows:

- **Reverse mouse scrolling** — flips the scroll direction of wheel mice only. The trackpad keeps your "natural scrolling" setting.
- **Smooth scrolling** — each wheel notch becomes a short glide instead of a jump. Every notch scrolls the same distance (80 px) however fast you spin, like on Windows, with no macOS scroll acceleration.
- **Side buttons go back / forward** — the mouse's back and forward buttons navigate in Safari, Chrome, Finder and any app that supports trackpad swipe navigation. It works the same on any keyboard layout.
- **Launch at login** — turned on the first time you run the app.

You can toggle each feature from the mouse icon in the menu bar.

## Requirements

- macOS 13 or later (Apple silicon or Intel)
- Xcode command line tools, to build it

## Build and install

```bash
./build.sh --install
```

This builds `build/Mouse Fixer.app`, copies it to `/Applications` and starts it. To build without installing, run `./build.sh`.

The script signs the app with your Apple Development or Developer ID certificate if you have one. Without a certificate it uses ad-hoc signing, and macOS then asks for Accessibility permission again after every rebuild.

## Permissions

On first launch, macOS asks for **Accessibility** permission. The app needs it to read and change mouse events. You can also grant it in System Settings → Privacy & Security → Accessibility, or from the app's menu. The app starts working as soon as you allow it, without a restart.

## How it works

- A global event tap watches scroll and extra-mouse-button events.
- A scroll event comes from a wheel mouse if it is line-based, or if it is continuous with no gesture or momentum phase. The app reverses those events in place. Trackpad events (and Magic Mouse events) have a phase, so the app leaves them alone.
- With smooth scrolling on, the app swallows each line-based wheel event and keeps only its direction. It adds 80 px to a target distance and posts pixel-based scroll events at 120 frames per second, each covering 15% of what's left. That gives a glide of about 200 ms. Changing direction cancels the rest of the glide, and touching the trackpad stops it.
- When you press a side button, the app swallows the press and posts a fake two-finger navigation swipe instead. The swipe uses undocumented event fields, so a future macOS update could break it.

## License

[PolyForm Noncommercial 1.0.0](LICENSE.md). Anyone can use, copy, modify and share this app for any noncommercial purpose. You may not sell it or use it commercially.
