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

    solo on [display] [--dry-run]       Disconnect all external displays, or only one.
    solo off [display] [--dry-run]      Reconnect all external displays, or only one.
    solo toggle [display] [--dry-run]   Toggle all external displays, or only one.
    solo status [--json]                List displays, or print JSON.
    solo --help                         Show the command help.
    solo --version                      Show the version.

The display argument is an ID, a UUID, or a full or partial monitor name.
Name and UUID matching ignore case. An argument that contains only digits
always matches an ID, never a name. A UUID never falls back to name matching.
The built-in display cannot be selected.

`solo on 2` turns monitor 2 OFF (solo mode on for that monitor). `solo off 2`
brings it back. Other examples:

    solo on q27       Select a monitor by a partial name.
    solo toggle 2     Toggle only monitor 2.

Add `--dry-run` as the last argument to print the plan without changing
anything. `solo status` takes no argument except `--json`.

IDs can change after a restart or a new connection. For two monitors of the
same model, or in a shortcut, the UUID is the stable choice. Use the UUID from
`solo status`.

macOS gives no UUID for a disconnected monitor, so `solo` uses the ID and UUID
that it saved. If the ID changes while the monitor is disconnected,
`solo off <UUID>` can fail. Then run `solo off` with no argument, which tries
all disconnected external displays, or unplug and replug the cable.

`solo status --json` prints a JSON array. This example uses invented values:

    [
      {
        "id": 2,
        "kind": "external",
        "main": false,
        "name": "Example Monitor",
        "online": true,
        "uuid": "12345678-1234-1234-1234-123456789ABC"
      }
    ]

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
