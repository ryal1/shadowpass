# SHADOWPASS 1.0

A terminal password generator for Kali Linux (and any Debian-based system), written in Bash. It generates passwords locally with a cryptographically secure random source, scores their strength, copies them to the clipboard, and exports them to TXT or CSV. It never touches the network.

```
   ████  █   █   ███   ████    ███   █   █  ████    ███    ████   ████
  █      █   █  █   █  █   █  █   █  █   █  █   █  █   █  █      █
   ███   █████  █████  █   █  █   █  █ █ █  ████   █████   ███    ███
      █  █   █  █   █  █   █  █   █  ██ ██  █      █   █      █      █
  ████   █   █  █   █  ████    ███   █   █  █      █   █  ████   ████
```

## Features

| Area | What you get |
|---|---|
| Generation | Lengths 8 to 256, batches of up to 500, at least one character from every selected class |
| Characters | Upper, lower, digits, special; exclude look-alikes (`O 0 I l 1 \|`); custom symbols; custom extra characters or custom-only sets |
| Randomness | `openssl rand` (falls back to `/dev/urandom`), rejection sampling (no modulo bias), Fisher-Yates shuffle. Bash `$RANDOM` is never used |
| Analyzer | Length, class diversity, entropy in bits, penalties for repeats, sequences, common words and keyboard walks, WEAK / MODERATE / STRONG / VERY STRONG, offline crack-time estimate, recommendations |
| Export | TXT or CSV, any directory, timestamps, files `chmod 600`, never overwrites without confirmation |
| Clipboard | xclip, xsel or wl-clipboard, detected automatically, install help when missing, auto-clear after N seconds |
| Settings | Default length and count, symbols, toggles, export defaults, saved profiles, all via an interactive menu |
| CLI mode | Scriptable flags (`-l 24 -n 5 -c uld -x --rate --copy --analyze`) |

## Project structure

```
SHADOWPASS/
├── shadowpass.sh          entry point: UI, menus, settings, profiles, CLI
├── config/settings.conf   default settings and profiles (parsed, never executed)
├── modules/
│   ├── generator.sh       secure RNG, character sets, password and batch generation
│   ├── strength.sh        entropy model, rating, report, analyzer menu
│   ├── clipboard.sh       xclip / xsel / wl-clipboard, auto-clear
│   └── export.sh          TXT / CSV export with permission and overwrite protection
├── assets/banner.txt      ASCII logo
├── output/                default export folder
├── logs/                  event log (never contains passwords)
├── tests/run_tests.sh     automated test suite
├── install.sh / uninstall.sh
├── README.md
└── LICENSE
```

## Requirements

Everything is preinstalled on Kali: `bash >= 4.4`, `coreutils` (`od`, `tr`, `head`, `mktemp`, `stat`), `awk`.
Recommended: `openssl`. Optional: `xclip` or `xsel` (X11) or `wl-clipboard` (Wayland).

```bash
sudo apt update
sudo apt install -y openssl gawk coreutils xclip      # xclip is optional
```

## Install

```bash
# from the project folder
chmod +x shadowpass.sh install.sh uninstall.sh tests/run_tests.sh

sudo ./install.sh              # system-wide -> /opt/shadowpass, command: shadowpass
./install.sh --user            # per-user    -> ~/.local/share/shadowpass
sudo ./install.sh --with-deps  # also installs xclip, openssl, gawk via apt
```

You can also run it straight from the folder with no installation: `./shadowpass.sh`.

Settings, logs and exports live next to the program when that folder is writable, otherwise in `~/.shadowpass/`. Set `SHADOWPASS_HOME=/some/dir` to choose another location.

## Run

```bash
shadowpass                       # interactive dashboard
shadowpass -l 24 -n 5            # five 24-character passwords
shadowpass -l 32 -c uld -x       # no symbols, no look-alike characters
shadowpass --profile wifi-key    # use a saved profile
shadowpass -l 20 --rate          # password<TAB>rating
shadowpass --copy                # copy the first password to the clipboard
printf '%s' 'Tr0ub4dor&3' | shadowpass --analyze
shadowpass --help
```

Menu: `[1]` Generate, `[2]` Generate multiple, `[3]` Custom generator (this run only), `[4]` Strength analyzer, `[5]` Settings and profiles, `[6]` Save / export, `[7]` About, `[8]` Exit (wipes the session from memory).

After each generation: `C` copy, `A` analyze, `S` save/export, `R` regenerate, Enter to go back.

## Configuration

`config/settings.conf` is plain `KEY=VALUE`. It is read line by line and each value is validated, so a tampered file cannot run commands. Invalid lines are ignored and noted in the log. Keys are documented at the top of the file.

Profiles are lines of the form `PROFILE.name=LENGTH|COUNT|UPPER|LOWER|DIGITS|SYMBOLS|EXCLUDE_SIMILAR|SYMBOL_SET`. Manage them under Settings, then Profiles.

## Security design

- **Entropy**: OpenSSL's CSPRNG or the kernel's `/dev/urandom`. Never `$RANDOM`.
- **Uniformity**: 32-bit values are rejection-sampled, so every character is equally likely.
- **Memory**: passwords are held only in shell variables for the session and wiped on exit (menu `8`, Ctrl-C, or EOF). Bash cannot guarantee that freed memory is zeroed, so treat a shared or compromised machine as untrusted.
- **Argument safety**: passwords are never passed as command-line arguments (those show up in `ps`). The analyzer reads hidden input or stdin. The clipboard tool receives the password on stdin.
- **Logs**: record events such as "generated 5 passwords, length 16", never the passwords.
- **Files**: created with `umask 077` and `chmod 600`, written to a temp file and moved into place. Existing files are never replaced without an explicit yes. File names are restricted to `A-Za-z0-9._-`.
- **Input**: every number, character set, directory and file name is validated.
- **Network**: none. The program makes no network calls at all.
- **Clipboard**: the auto-clear only wipes the clipboard if it still holds the password you copied. Clipboard managers can keep their own history, so consider disabling those for passwords.
- Exports are plaintext by design. Delete them when you are done, or move the passwords into a password manager.

## Testing

```bash
./tests/run_tests.sh
```

The suite runs in a temporary directory and checks: input validation, randomness range and uniformity (both OpenSSL and `/dev/urandom` sources), exact lengths 8 to 256, uniqueness, class guarantees, exclusion of look-alikes, custom and glob-character sets, strength ratings and tips, config parsing (including injection attempts and round-tripping of awkward characters), export formats, permissions and overwrite protection, the CLI and scripted menu sessions.

Manual checks worth doing once:

```bash
./shadowpass.sh                           # walk through every menu entry
ls -l ~/.shadowpass/output/               # exports show -rw-------
shadowpass --copy && xclip -o -selection clipboard   # needs xclip and a desktop session
```

## Troubleshooting

| Symptom | Fix |
|---|---|
| `bash 4.4 or newer` error | macOS ships bash 3.2. Use Kali/Linux or install a newer bash |
| "Missing required tools" | `sudo apt install -y coreutils gawk` |
| "Unable to read secure random data" | `/dev/urandom` and `openssl` are both unreachable (restricted container?). Install `openssl` or fix permissions |
| Clipboard says not installed | `sudo apt install -y xclip` (X11) or `wl-clipboard` (Wayland) |
| "No graphical session detected" | `DISPLAY` is empty, typically over plain SSH. Use `ssh -X`, or copy from the terminal |
| Box characters look broken | The locale is not UTF-8. Run `export LANG=en_US.UTF-8` (SHADOWPASS falls back to ASCII automatically) |
| Colours unwanted | `NO_COLOR=1 shadowpass` or `--no-color` |
| `command not found: shadowpass` after `--user` install | Add `~/.local/bin` to `PATH` |
| Settings not saving | The data folder must be writable; check `ls -ld ~/.shadowpass` or set `SHADOWPASS_HOME` |
| Reset everything | Menu `5`, then `15`, or delete `~/.shadowpass/config/settings.conf` |

## Uninstall

```bash
sudo ./uninstall.sh                  # system install
./uninstall.sh --user                # per-user install
./uninstall.sh --user --purge        # also delete ~/.shadowpass (settings, logs, exports)
```

Your data folder (including exported password files) is kept unless you pass `--purge`.

## Upgrading

Pull or copy the new files and re-run `install.sh`. Your settings in `~/.shadowpass` are untouched. Each module is a separate file with a documented public API at its top, so features can be changed in one place.

## License

MIT, see `LICENSE`.
