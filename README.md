<div align="center">

# NotchLock •ᴗ•

**Lock your keyboard, mouse and gestures – right from the notch.**<br>
For cats on the keyboard, kids watching videos, or cleaning your Mac.

<img src="docs/demo.gif" width="460" alt="NotchLock: hover the notch, lock, countdown, locked">

[**⬇ Download**](https://github.com/LukasRahn/NotchLock/releases/latest) · macOS 14+ · Apple Silicon

</div>

## How it works

1. Hover the notch → settings slide open
2. Click **Lock** (or press **⌃⌥⌘L**) → 3 · 2 · 1 → locked
3. Press **⌃⌥⌘L** → unlocked

✨ **Cleaning mode:** locks everything for exactly one minute.

## You can't lock yourself out

| What happens | Result |
|---|---|
| App crashes, quits, or the Mac restarts | unlocked instantly |
| ⌃⌥⌘L | always unlocks – even in password mode |
| Emergency timeout runs out | unlocked – with timeout and unlock-on-sleep both off, 60 min still apply |
| Lid closed, sleep, lock screen | unlocked (can be turned off) |

> A child lock, **not** theft protection. Walking away? Press ⌃⌘Q.

## Install

1. Download [`NotchLock.zip`](https://github.com/LukasRahn/NotchLock/releases/latest), unzip, move to **Applications**.
2. The app isn't notarized by Apple, so allow it once:
   **System Settings → Privacy & Security → "Open Anyway"**
   – or run `xattr -dr com.apple.quarantine /Applications/NotchLock.app`
3. Allow **Accessibility** access the first time you lock.

<details>
<summary><b>Settings</b></summary>
<br>
<img src="docs/settings.png" width="380" alt="Settings">

- **Keyboard / Mouse & scrolling / Gestures** – what gets locked
- **Emergency timeout** – off, 5, 15, 30, 60 min
- **Master key** – ⌃⌥⌘L or a password you type blind (case-insensitive, stored only as a hash)
- **Unlock on sleep**, **Launch at login**
</details>

<details>
<summary><b>Build it yourself</b></summary>
<br>

Only needs the Command Line Tools, no Xcode:

```sh
./build.sh && open NotchLock.app
```

Ad-hoc signed builds lose Accessibility access after every rebuild (`tccutil reset Accessibility local.notchlock`). To keep it, create a code signing certificate named "NotchLock Dev" in Keychain Access – `build.sh` picks it up automatically.
Regenerate the README images: `tools/render.sh`
</details>
