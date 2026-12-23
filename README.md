# LidAwake

Menu bar app that runs `caffeinate` and sets `pmset -a disablesleep 1`, so the Mac stays awake with the lid closed.

- **Build:** `./build.sh`, then move `build/LidAwake.app` to `/Applications`.
- **Launch at login:** run `/Applications/LidAwake.app/Contents/MacOS/LidAwake --register-login-item` once.
  Turn it off in System Settings → General → Login Items.
- **Cup icon (on):** left-click turns it off; right-click shows time left and other durations.
- **Moon icon (off):** click to choose a duration.

The first use asks for an admin password and installs `/etc/sudoers.d/lidawake-<uid>`, which lets your user
run only `pmset -a disablesleep 0` and `1` without a password. That is how sleep is restored unattended.

**Uninstall:** turn it off, quit, delete the app, then `sudo rm /etc/sudoers.d/lidawake-$(id -u)`.
