# solo

Disconnects an external display in software and reconnects it later, without
unplugging the cable. Like "PC screen only" on Windows.

## Build

    make

## Install

    make install

This copies `solo` to `~/.local/bin/solo`.

## Commands

    solo on       Solo mode on: use only the built-in display.
    solo off      Solo mode off: reconnect external displays.
    solo toggle   On if an external display is online, else off.
    solo status   List displays: id, kind, online/offline, main.

Add `--dry-run` after `on`, `off`, or `toggle` to print the plan without
changing anything.

## Recovery

If the external display does not come back after `solo off`, unplug and replug
the cable, or log out and log back in. The tool changes display settings for
the login session only (`.forSession`), so a logout or restart is expected to
restore the display.

## Shortcut

To bind a keyboard shortcut with the Apple Shortcuts app:

1. Create a new shortcut.
2. Add the action "Run Shell Script".
3. Set the shell script to the full path to `solo` with the argument `toggle`,
   for example: `/Users/you/.local/bin/solo toggle`
4. Assign a keyboard shortcut or add it to the menu bar.

## Warning

`solo` uses a private Apple function (`SLSConfigureDisplayEnabled` in
SkyLight.framework) that a macOS update can break. If a future macOS update
stops `solo` from working, use the recovery steps above.
