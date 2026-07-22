# MacFans

Fan control for Apple Silicon Macs. CLI tool and menu bar app.

## Install

Download the latest `.pkg` from [Releases](../../releases). Right-click → Open to
bypass Gatekeeper (required once for unsigned apps). The installer places MacFans.app
in /Applications and configures sudoers for password-free fan control.

## Build from source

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

## Release process

1. Create a release branch from `dev` (e.g. `release/1.2.0`)
2. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `Info.plist`
3. Merge to `main`
4. Tag: `git tag v1.2.0 && git push --tags`
5. GitHub Actions builds the `.pkg` and publishes it to Releases
