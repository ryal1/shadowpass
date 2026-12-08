#!/usr/bin/env bash
# SHADOWPASS installer
#   sudo ./install.sh              system-wide: /opt/shadowpass + /usr/local/bin/shadowpass
#   ./install.sh --user            per-user:    ~/.local/share/shadowpass + ~/.local/bin/shadowpass
#   sudo ./install.sh --with-deps  also apt-installs xclip, openssl, gawk
set -euo pipefail

SRC="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
MODE=""
DEPS=0

for a in "$@"; do
    case $a in
        --user) MODE=user ;;
        --system) MODE=system ;;
        --with-deps) DEPS=1 ;;
        -h|--help) sed -n '2,5p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $a" >&2; exit 2 ;;
    esac
done
[[ -n $MODE ]] || { if (( EUID == 0 )); then MODE=system; else MODE=user; fi; }

if [[ $MODE == system ]]; then
    (( EUID == 0 )) || { echo "[-] System install needs root. Re-run with sudo, or use --user." >&2; exit 1; }
    DEST=/opt/shadowpass
    LINK=/usr/local/bin/shadowpass
else
    DEST="${XDG_DATA_HOME:-$HOME/.local/share}/shadowpass"
    LINK="$HOME/.local/bin/shadowpass"
fi

if (( DEPS )); then
    if command -v apt-get >/dev/null 2>&1 && (( EUID == 0 )); then
        echo "[*] Installing dependencies..."
        apt-get update -y && apt-get install -y xclip openssl gawk coreutils
    else
        echo "[!] --with-deps needs root and apt-get. Run: sudo apt update && sudo apt install -y xclip openssl gawk" >&2
    fi
fi

command -v od >/dev/null && command -v awk >/dev/null || { echo "[-] Missing od/awk: sudo apt install -y coreutils gawk" >&2; exit 1; }
(( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4) )) || { echo "[-] bash >= 4.4 required." >&2; exit 1; }

echo "[*] Installing SHADOWPASS to $DEST"
mkdir -p "$DEST" "$(dirname "$LINK")"
for item in shadowpass.sh config modules assets README.md LICENSE install.sh uninstall.sh tests; do
    [[ -e $SRC/$item ]] && cp -a "$SRC/$item" "$DEST/"
done
mkdir -p "$DEST/output" "$DEST/logs"
chmod 755 "$DEST/shadowpass.sh" "$DEST/install.sh" "$DEST/uninstall.sh" "$DEST/tests/run_tests.sh" 2>/dev/null || true
if [[ $MODE == system ]]; then
    chown -R root:root "$DEST"; chmod -R go-w "$DEST"
    chmod 755 "$DEST/output" "$DEST/logs"
    echo "    Per-user data (settings, logs, exports) will live in ~/.shadowpass"
else
    chmod 700 "$DEST/output" "$DEST/logs"
fi
ln -sf "$DEST/shadowpass.sh" "$LINK"

echo "[+] Installed. Run:  shadowpass"
if [[ $MODE == user && ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
    echo "[!] Add ~/.local/bin to PATH:  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.bashrc"
fi
command -v xclip >/dev/null || command -v xsel >/dev/null || command -v wl-copy >/dev/null \
    || echo "[!] Optional: clipboard support  ->  sudo apt install -y xclip"
