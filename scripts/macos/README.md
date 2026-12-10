Open up a terminal and run this command to install GlistEngine:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/GlistEngine/InstallScripts/main/scripts/macos/install-glist.sh)"
```

Apple Silicon Macs get the libraries from Homebrew. Intel Macs get them from [MacPorts](https://www.macports.org), since Homebrew no longer supports them; the installer installs MacPorts on macOS 11 to 26 when it is missing.

## Options

The installer asks nothing it does not have to when given these, as flags or as environment variables:

| Flag | Environment variable | Effect |
| --- | --- | --- |
| `--github-user NAME` | `GLIST_GITHUB_USERNAME=NAME` | Clone GlistEngine and GlistApp from NAME's forks instead of GlistEngine's own. Without it, the installer asks on a terminal and uses GlistEngine's. |
| `--unattended` | `GLIST_UNATTENDED=1` | Ask no questions. sudo may still ask for your password, which is needed only for the Command Line Tools, a first Homebrew install, MacPorts and Eclipse. |
| `--no-eclipse` | `GLIST_NO_ECLIPSE=1` | Skip Eclipse: Gatekeeper is left on, and nothing is signed or linked into /Applications. |
| `--skip-brew` | | Leave Homebrew, or MacPorts on Intel, and its packages alone. |

It reports each step as `==> [n/total] name` and ends with `==> Done: ...` or `==> Failed: ...`, so a program running it, such as Glist Studio, can show progress.

For example, without questions or Eclipse:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/GlistEngine/InstallScripts/main/scripts/macos/install-glist.sh)" -- --unattended --no-eclipse
```
