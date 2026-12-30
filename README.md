# solo

Disconnects an external display in software and reconnects it later, without
unplugging the cable. Like "PC screen only" on Windows.

## Requirements

- A Mac with Apple silicon.
- Tested only on an M1 with macOS 27.3.
- The MacBook screen must be on (lid open).

## Install

    npm install -g solo-display

### From source

This needs the Apple Command Line Tools.

    make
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

1. In the Shortcuts app, go to Settings > Advanced and turn on
   "Allow Running Scripts".
2. Run `which solo` in Terminal. It prints the full path to use. If you use a
   Node version manager, the path can change when the Node version changes.
3. Create a new shortcut.
4. Add the action "Run Shell Script".
5. Set the shell script to the full path to `solo` with the argument `toggle`,
   for example: `/Users/you/.local/bin/solo toggle`
6. Assign a keyboard shortcut or add it to the menu bar.

## Warning

`solo` uses a private Apple function (`SLSConfigureDisplayEnabled` in
SkyLight.framework) that a macOS update can break. If a future macOS update
stops `solo` from working, use the recovery steps above.

## License

MIT. See `LICENSE`.
