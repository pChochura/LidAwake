#!/bin/sh
# Installs or updates LidAwake from the latest GitHub release.
set -eu

main() {
    app=/Applications/LidAwake.app
    if [ "$(uname)" != Darwin ] || [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 14 ]; then
        echo "LidAwake needs macOS 14 or later." >&2
        exit 1
    fi
    if [ ! -w /Applications ]; then
        echo "You need an administrator account to install into /Applications." >&2
        exit 1
    fi

    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    echo "Downloading LidAwake..."
    curl -fsSL -o "$tmp/LidAwake.zip" https://github.com/pChochura/LidAwake/releases/latest/download/LidAwake.zip
    ditto -x -k "$tmp/LidAwake.zip" "$tmp"
    codesign --verify "$tmp/LidAwake.app"

    # Quitting a running copy ends its session and restores normal sleep.
    while pkill -x LidAwake; do sleep 1; done
    rm -rf "$app"
    ditto "$tmp/LidAwake.app" "$app"
    open "$app"
    echo "Installed. Look for the LidAwake icon in your menu bar."
    echo "To stay awake with the lid closed too, turn that on: right-click the icon, then Settings."
}

# Called last so that a partial download runs nothing.
main
