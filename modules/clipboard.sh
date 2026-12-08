#!/usr/bin/env bash
# =============================================================================
# SHADOWPASS - modules/clipboard.sh
# Clipboard integration (xclip, xsel or wl-clipboard) with auto-clear.
#
#   sp_clip_detect            -> SP_CLIP_TOOL ("xclip" | "xsel" | "wl-copy" | "")
#   sp_clip_install_help      print installation instructions
#   sp_clip_copy PASSWORD     copy, then schedule a wipe (CFG_CLIP_CLEAR seconds)
# =============================================================================

SP_CLIP_TOOL=""

sp_clip_detect() {
    SP_CLIP_TOOL=""
    if [[ -n ${WAYLAND_DISPLAY:-} ]] && command -v wl-copy >/dev/null 2>&1; then
        SP_CLIP_TOOL="wl-copy"
    elif command -v xclip >/dev/null 2>&1; then
        SP_CLIP_TOOL="xclip"
    elif command -v xsel >/dev/null 2>&1; then
        SP_CLIP_TOOL="xsel"
    elif command -v wl-copy >/dev/null 2>&1; then
        SP_CLIP_TOOL="wl-copy"
    fi
    [[ -n $SP_CLIP_TOOL ]]
}

sp_clip_install_help() {
    printf '\n  %sNo clipboard utility found.%s Install one of these on Kali / Debian:\n\n' "$C_YEL" "$C_RST"
    printf '    %ssudo apt update && sudo apt install -y xclip%s        # X11 (recommended)\n' "$C_BCYN" "$C_RST"
    printf '    %ssudo apt update && sudo apt install -y xsel%s         # X11 alternative\n' "$C_BCYN" "$C_RST"
    printf '    %ssudo apt update && sudo apt install -y wl-clipboard%s # Wayland\n\n' "$C_BCYN" "$C_RST"
}

# Internal: write stdin to the clipboard with the detected tool.
_sp_clip_write() {
    case $SP_CLIP_TOOL in
        xclip)   xclip -selection clipboard >/dev/null 2>&1 ;;
        xsel)    xsel --clipboard --input   >/dev/null 2>&1 ;;
        wl-copy) wl-copy                    >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}

_sp_clip_read() {
    case $SP_CLIP_TOOL in
        xclip)   xclip -selection clipboard -o 2>/dev/null ;;
        xsel)    xsel --clipboard --output 2>/dev/null ;;
        wl-copy) wl-paste -n 2>/dev/null ;;
    esac
}

_sp_clip_clear() {
    case $SP_CLIP_TOOL in
        xclip)   printf '' | xclip -selection clipboard >/dev/null 2>&1 ;;
        xsel)    xsel --clipboard --clear >/dev/null 2>&1 ;;
        wl-copy) wl-copy --clear >/dev/null 2>&1 ;;
    esac
}

# Wipe the clipboard after N seconds, but only if it still holds our password.
_sp_clip_schedule_clear() {
    local pw=$1 secs=$2
    (
        sleep "$secs"
        cur=$(_sp_clip_read)
        [[ $cur == "$pw" ]] && _sp_clip_clear
    ) >/dev/null 2>&1 &
    disown "$!" 2>/dev/null || true
}

# sp_clip_copy PASSWORD : returns 0 on success; prints its own diagnostics.
sp_clip_copy() {
    local pw=$1
    if ! sp_clip_detect; then
        sp_clip_install_help
        return 1
    fi
    if [[ -z ${DISPLAY:-} && -z ${WAYLAND_DISPLAY:-} ]]; then
        sp_err "No graphical session detected (DISPLAY is not set). Clipboard needs a desktop session; over SSH use 'ssh -X' or copy the text manually."
        return 1
    fi
    if ! printf '%s' "$pw" | _sp_clip_write; then
        sp_err "Clipboard tool '$SP_CLIP_TOOL' failed to copy."
        sp_log ERROR "clipboard copy failed tool=$SP_CLIP_TOOL"
        return 1
    fi
    sp_ok "Copied to clipboard using ${SP_CLIP_TOOL}."
    if (( CFG_CLIP_CLEAR > 0 )); then
        _sp_clip_schedule_clear "$pw" "$CFG_CLIP_CLEAR"
        sp_info "Clipboard will be cleared in ${CFG_CLIP_CLEAR}s."
    fi
    sp_log INFO "password copied to clipboard"
    return 0
}
