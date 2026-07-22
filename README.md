# MacFans

Fan control for Apple Silicon Macs. CLI tool and menu bar app.

## Build

```
make
```

Produces:
- `macfans` — CLI tool
- `MacFans.app` — menu bar app

Requires Xcode command line tools (`xcode-select --install`).

## Install

```
# Menu bar app → /Applications (includes sudoers rule for password-free fan control)
make install

# CLI only → /usr/local/bin
make install-cli
```

`make install` adds a sudoers entry so the app can change fan speeds without prompting for a password. Only the bundled `macfans-cli` binary is granted passwordless sudo.

## CLI usage

```
macfans                Show temperatures and fan speeds
macfans set <rpm>      Set all fans to <rpm>
macfans set <n> <rpm>  Set fan <n> to <rpm>
macfans max            Set all fans to maximum
macfans auto           Restore automatic control
```

Fan speed changes require `sudo`.

## Uninstall

```
make uninstall
```
