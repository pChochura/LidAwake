<p align="center">
  <img src="assets/banner.png" alt="LidAwake: close the lid, your Mac keeps going. A pill at the top of the screen says it is awake until 11:30, and its menu shows the time left and duration presets.">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-29170f?logo=apple" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Apple_silicon_%2B_Intel-29170f" alt="Apple silicon and Intel">
  <a href="https://github.com/pChochura/LidAwake/releases/latest"><img src="https://img.shields.io/github/v/release/pChochura/LidAwake?color=f5ab45" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/pChochura/LidAwake?color=f5ab45" alt="MIT license"></a>
</p>

LidAwake is a small menu bar app that keeps your Mac awake with the lid closed, for a set time or until you turn it off.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/pChochura/LidAwake/main/install.sh | sh
```

**To stay awake with the lid closed,** right-click the icon, choose **Settings…** and turn on **Stay awake with the lid closed**. It's off by default because it needs an admin password.

To update, open **Settings… → App Updates**, or run the install command again (which ends any session in progress).

## Use

| Icon | Meaning | Left-click | Right-click |
| --- | --- | --- | --- |
| 🌙 Moon | Mac sleeps normally | Choose a duration | Choose a duration |
| ☕ Cup | Mac stays awake | Turn off | See time left or change the duration |

Choose a preset duration or keep it on indefinitely. The icon follows the real system setting, so it is right even if you change it in Terminal.

A short banner at the top of the screen tells you whenever the mode changes, including when the time runs out. You can turn it off in Settings.

**Turn Off Screen** in the menu makes the screen go dark while your Mac keeps working. Move the mouse or press a key to wake it. Your Mac may lock, depending on System Settings → Lock Screen.

### Settings

Right-click the icon and choose **Settings…** to:

- add or remove the preset durations
- turn the closed-lid option on or off
- choose what `caffeinate` prevents: idle sleep (`-i`), display sleep (`-d`), disk sleep (`-m`) or system sleep on power adapter (`-s`)
- turn off the screen automatically 3 seconds after LidAwake turns on (off by default)
- change the global shortcuts, choose how long they turn LidAwake on for, or turn them off
- turn the mode change banners on or off
- pause `caffeinate` from 2 to 4 AM so it can't delay macOS updates scheduled for tonight (off by default)
- check for LidAwake updates, or install them automatically every day, week or month (off by default)

By default, only `-i` is on. Changes also apply to a session that is already on.

### macOS updates and restarts

A restart ends whatever was running on your Mac, but not your LidAwake session: it continues the next time LidAwake opens, unless its time has run out. Set LidAwake to launch at login (see below) to make that automatic. Quitting LidAwake yourself ends the session.

macOS may put off an overnight update while `caffeinate` is running. If you leave LidAwake on for days, turn on **Pause overnight for macOS updates** in Settings or install updates yourself.

### Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>L</kbd> | Turn LidAwake on or off |
| <kbd>⌥</kbd><kbd>⌘</kbd><kbd>L</kbd> | Turn LidAwake on and the screen off. If it's already on, only the screen turns off |

These two work in any app. They turn LidAwake on indefinitely unless you choose a duration in Settings, where you can also change the keys or turn each one off.

With the menu open:

| Shortcut | Action |
| --- | --- |
| <kbd>⌘</kbd><kbd>1</kbd> to <kbd>⌘</kbd><kbd>9</kbd> | Start one of the first nine presets |
| <kbd>⌘</kbd><kbd>0</kbd> | Keep awake indefinitely |
| <kbd>⌘</kbd><kbd>T</kbd> | Turn off |
| <kbd>⌘</kbd><kbd>S</kbd> | Turn off the screen |
| <kbd>⌘</kbd><kbd>,</kbd> | Open Settings |
| <kbd>⌘</kbd><kbd>Q</kbd> | Quit |

> [!WARNING]
> A closed Mac that stays awake gets warm and uses battery. Don't put it in a bag while LidAwake is on.

<details>
<summary><b>Launch at login</b></summary>

Run this once:

```sh
/Applications/LidAwake.app/Contents/MacOS/LidAwake --register-login-item
```

To undo it, go to System Settings → General → Login Items.
</details>

<details>
<summary><b>How it works, and why it asks for your password</b></summary>

By default, LidAwake only runs `caffeinate -i`, which needs no password. With the closed-lid option on, it also sets `pmset -a disablesleep 1`. When you turn LidAwake off, the time runs out, or the app quits or crashes, it sets `disablesleep` back to `0`. macOS remembers this setting across restarts, so if a power loss leaves it on, LidAwake sets it back the next time it opens.

Changing that setting needs root. The first time you use the closed-lid option, macOS asks for an admin password and LidAwake adds `/etc/sudoers.d/lidawake-<uid>`. It lets your user run only `pmset -a disablesleep 0`, `pmset -a disablesleep 1` and the command that deletes this file without a password, so sleep can be restored while you're away.

Turning the closed-lid option off deletes the file. If you turn off lid sleep prevention that was set outside LidAwake, the app asks for the password and removes the permission again right after.
</details>

<details>
<summary><b>Build from source</b></summary>

Needs the Xcode Command Line Tools.

```sh
git clone https://github.com/pChochura/LidAwake.git && cd LidAwake && ./build.sh
```

The app is created at `build/LidAwake.app`.
</details>

<details>
<summary><b>Uninstall</b></summary>

Turn off the closed-lid option in Settings, which removes the admin permission, then quit LidAwake and delete it from `/Applications`.
</details>

## License

[MIT](LICENSE)
