#!/usr/bin/env bash
# SHADOWPASS uninstaller
#   sudo ./uninstall.sh            remove the system-wide install
#   ./uninstall.sh --user          remove the per-user install
#   add --purge to also delete ~/.shadowpass (settings, logs, exported passwords)
#   add -y to skip confirmations
set -euo pipefail

MODE=""; PURGE=0; YES=0
for a in "$@"; do
    case $a in
        --user) MODE=user ;;
        --system) MODE=system ;;
        --purge) PURGE=1 ;;
        -y|--yes) YES=1 ;;
        -h|--help) sed -n '2,6p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $a" >&2; exit 2 ;;
    esac
done
[[ -n $MODE ]] || { if (( EUID == 0 )); then MODE=system; else MODE=user; fi; }

if [[ $MODE == system ]]; then
    (( EUID == 0 )) || { echo "[-] Run with sudo (or use --user)." >&2; exit 1; }
    DEST=/opt/shadowpass; LINK=/usr/local/bin/shadowpass
else
    DEST="${XDG_DATA_HOME:-$HOME/.local/share}/shadowpass"; LINK="$HOME/.local/bin/shadowpass"
fi

confirm() { (( YES )) && return 0; read -r -p "$1 [y/N] " r; [[ ${r,,} == y || ${r,,} == yes ]]; }

removed=0
if [[ -L $LINK ]]; then rm -f -- "$LINK"; echo "[+] Removed $LINK"; removed=1; fi
if [[ -d $DEST && -f $DEST/shadowpass.sh ]]; then
    if confirm "Delete $DEST ?"; then rm -rf -- "$DEST"; echo "[+] Removed $DEST"; removed=1; fi
fi
(( removed )) || echo "[*] Nothing to remove for the $MODE install."

DATA="${SHADOWPASS_HOME:-$HOME/.shadowpass}"
if [[ -d $DATA ]]; then
    if (( PURGE )); then
        if confirm "Permanently delete $DATA (settings, logs and any exported passwords)?"; then
            rm -rf -- "$DATA"; echo "[+] Removed $DATA"
        fi
    else
        echo "[*] User data kept in $DATA (re-run with --purge to delete it)."
    fi
fi
echo "[+] Uninstall complete."
