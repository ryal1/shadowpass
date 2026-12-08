#!/usr/bin/env bash
# =============================================================================
#  SHADOWPASS v1.0 - Secure Password Generator for Kali Linux
#
#  Usage:  shadowpass.sh                 interactive dashboard
#          shadowpass.sh [options]       non-interactive (see --help)
#
#  Layout: modules/generator.sh  secure generation
#          modules/strength.sh   strength analyzer
#          modules/clipboard.sh  xclip / xsel / wl-clipboard
#          modules/export.sh     TXT / CSV export
#  This file: UI helpers, configuration, profiles, menus, CLI parsing.
# =============================================================================

set -u
set -o pipefail

SP_VERSION="1.0"
SP_NAME="SHADOWPASS"
SP_SELF="$(readlink -f "${BASH_SOURCE[0]}")"
SP_ROOT="${SP_SELF%/*}"
SP_DATA=""

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
    printf 'SHADOWPASS needs bash 4.4 or newer (found %s).\n' "$BASH_VERSION" >&2
    exit 1
fi

# --------------------------------------------------------------- modules -----
for _m in generator strength clipboard export; do
    if [[ -r $SP_ROOT/modules/$_m.sh ]]; then
        # shellcheck source=/dev/null
        source "$SP_ROOT/modules/$_m.sh"
    else
        printf 'SHADOWPASS: missing module %s/modules/%s.sh - reinstall the application.\n' "$SP_ROOT" "$_m" >&2
        exit 1
    fi
done
unset _m

# --------------------------------------------------------------- colours -----
C_RST="" C_BOLD="" C_DIM="" C_GRN="" C_BGRN="" C_CYN="" C_BCYN="" C_RED="" C_YEL="" C_WHT=""
SP_TTY=0
SP_ANIM=0
SP_UTF8=0
SP_ARROW=">"
BOX_TL="+" BOX_TR="+" BOX_BL="+" BOX_BR="+" BOX_H="-" BOX_V="|"
SP_BAR_ON="#" SP_BAR_OFF="-"
SP_RNG_NAME="/dev/urandom"
SP_BOX_W=60

sp_setup_terminal() {
    [[ -t 1 && -t 0 ]] && SP_TTY=1
    if [[ -t 1 && -z ${NO_COLOR:-} && ${TERM:-dumb} != dumb ]]; then
        C_RST=$'\033[0m';  C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
        C_GRN=$'\033[32m'; C_BGRN=$'\033[1;32m'
        C_CYN=$'\033[36m'; C_BCYN=$'\033[1;36m'
        C_RED=$'\033[1;31m'; C_YEL=$'\033[1;33m'; C_WHT=$'\033[1;97m'
    fi
    case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in
        *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*)
            SP_UTF8=1; SP_ARROW="▸"
            BOX_TL="┌" BOX_TR="┐" BOX_BL="└" BOX_BR="┘" BOX_H="─" BOX_V="│"
            SP_BAR_ON="█" SP_BAR_OFF="░" ;;
    esac
    if [[ ${SHADOWPASS_RNG:-auto} != urandom ]] && command -v openssl >/dev/null 2>&1; then
        SP_RNG_NAME="OpenSSL CSPRNG"
    fi
}

# ------------------------------------------------------------ small helpers --
sp_repeat() { local s; printf -v s '%*s' "$2" ''; printf '%s' "${s// /$1}"; }

sp_ok()   { printf '%s[+]%s %s\n' "$C_BGRN" "$C_RST" "$*"; }
sp_info() { printf '%s[*]%s %s\n' "$C_BCYN" "$C_RST" "$*"; }
sp_warn() { printf '%s[!]%s %s\n' "$C_YEL"  "$C_RST" "$*"; }
sp_err()  { printf '%s[-] ERROR:%s %s\n' "$C_RED" "$C_RST" "$*" >&2; }

sp_log() {
    (( ${CFG_LOGGING:-0} )) || return 0
    [[ -n $SP_DATA && -d $SP_DATA/logs ]] || return 0
    local f=$SP_DATA/logs/shadowpass.log ts size=0
    printf -v ts '%(%Y-%m-%dT%H:%M:%S%z)T' -1
    [[ -f $f ]] && size=$(stat -c %s "$f" 2>/dev/null || echo 0)
    (( size > 1048576 )) && mv -f "$f" "$f.1" 2>/dev/null
    ( umask 077; printf '%s [%s] %s\n' "$ts" "$1" "$2" >>"$f" ) 2>/dev/null
    return 0
}

sp_trim() {
    local s=$1
    s=${s#"${s%%[![:space:]]*}"}
    s=${s%"${s##*[![:space:]]}"}
    SP_CLEAN=$s
}

# sp_ask PROMPT [DEFAULT] -> SP_ANS
sp_ask() {
    local a
    if [[ -n ${2:-} ]]; then
        printf '  %s%s%s %s%s%s %s[%s]%s: ' "$C_BCYN" "$SP_ARROW" "$C_RST" "$C_WHT" "$1" "$C_RST" "$C_DIM" "$2" "$C_RST"
    else
        printf '  %s%s%s %s%s%s: ' "$C_BCYN" "$SP_ARROW" "$C_RST" "$C_WHT" "$1" "$C_RST"
    fi
    IFS= read -r a || { printf '\n'; sp_quit 0; }
    sp_trim "$a"
    SP_ANS=${SP_CLEAN:-${2:-}}
}

# sp_ask_int PROMPT DEFAULT MIN MAX -> SP_ANS (validated integer)
sp_ask_int() {
    while true; do
        sp_ask "$1" "$2"
        if sp_valid_int "$SP_ANS" "$3" "$4"; then SP_ANS=$SP_INT; return 0; fi
        sp_err "Enter a whole number between $3 and $4."
    done
}

# sp_ask_yn PROMPT DEFAULT(y|n) : returns 0 for yes
sp_ask_yn() {
    local a
    while true; do
        sp_ask "$1 (y/n)" "$2"
        a=${SP_ANS,,}
        case $a in y|yes) return 0 ;; n|no) return 1 ;; esac
        sp_err "Please answer y or n."
    done
}

sp_pause() {
    printf '\n  %sPress Enter to continue...%s' "$C_DIM" "$C_RST"
    IFS= read -r _ || { printf '\n'; sp_quit 0; }
}

# --------------------------------------------------------------- animation ---
# sp_loading MESSAGE [FRAMES]
sp_loading() {
    (( SP_ANIM )) || return 0
    local msg=$1 frames=${2:-12} i f='|/-\'
    printf '\033[?25l'
    for (( i = 0; i < frames; i++ )); do
        printf '\r  %s[%s]%s %s' "$C_BCYN" "${f:i%4:1}" "$C_RST" "$msg"
        sleep 0.05
    done
    printf '\r\033[2K\033[?25h'
}

# sp_progress CURRENT TOTAL LABEL
sp_progress() {
    (( SP_ANIM )) || return 0
    local cur=$1 total=$2 label=${3:-Working} w=30 fill pct
    pct=$(( cur * 100 / total ))
    fill=$(( cur * w / total ))
    printf '\r  %s%-11s%s %s%s%s%s%s %3d%%' "$C_CYN" "$label" "$C_RST" "$C_BGRN" \
        "$(sp_repeat "$SP_BAR_ON" "$fill")" "$C_DIM" "$(sp_repeat "$SP_BAR_OFF" $(( w - fill )))" "$C_RST" "$pct"
    (( cur >= total )) && printf '\r\033[2K'
    return 0
}

# ------------------------------------------------------------------- UI ------
sp_banner() {
    local line
    if [[ -r $SP_ROOT/assets/banner.txt ]]; then
        while IFS= read -r line; do
            (( SP_UTF8 )) || line=${line//█/#}
            printf '%s%s%s\n' "$C_BGRN" "$line" "$C_RST"
        done <"$SP_ROOT/assets/banner.txt"
    else
        printf '%s  == SHADOWPASS ==%s\n' "$C_BGRN" "$C_RST"
    fi
    printf '  %sSecure Password Generator%s %s|%s v%s %s|%s Kali Linux Edition\n' \
        "$C_BCYN" "$C_RST" "$C_DIM" "$C_RST" "$SP_VERSION" "$C_DIM" "$C_RST"
    printf '  %sEntropy: %s  |  offline only - passwords never leave this machine%s\n' "$C_DIM" "$SP_RNG_NAME" "$C_RST"
}

sp_screen_header() {
    (( SP_TTY )) && printf '\033[H\033[2J\033[3J'
    sp_banner
    printf '\n'
}

# sp_section TITLE
sp_section() { printf '  %s%s %s %s%s\n\n' "$C_BGRN" "$(sp_repeat "$BOX_H" 3)" "$1" "$(sp_repeat "$BOX_H" 3)" "$C_RST"; }

sp_box_top() {
    local t=" $1 " left=2 right
    right=$(( SP_BOX_W - left - ${#t} ))
    printf '%s%s%s%s%s%s%s%s%s\n' "$C_GRN" "$BOX_TL" "$(sp_repeat "$BOX_H" $left)" "$C_BGRN" "$t" "$C_GRN" \
        "$(sp_repeat "$BOX_H" "$right")" "$BOX_TR" "$C_RST"
}
sp_box_bottom() { printf '%s%s%s%s%s\n' "$C_GRN" "$BOX_BL" "$(sp_repeat "$BOX_H" "$SP_BOX_W")" "$BOX_BR" "$C_RST"; }
sp_box_text() { # plain text (ASCII), optional colour
    local t=${1:0:$((SP_BOX_W - 2))}
    printf '%s%s%s %s%-*s%s %s%s%s\n' "$C_GRN" "$BOX_V" "$C_RST" "${2:-}" $((SP_BOX_W - 2)) "$t" "$C_RST" "$C_GRN" "$BOX_V" "$C_RST"
}
sp_box_item() { # KEY LABEL HINT   (inner width 60 = 1+3+2+28+1+24+1)
    printf '%s%s%s %s%-3s%s  %s%-28s%s %s%-24s%s %s%s%s%s\n' "$C_GRN" "$BOX_V" "$C_RST" "$C_BCYN" "[$1]" "$C_RST" \
        "$C_WHT" "$2" "$C_RST" "$C_DIM" "$3" "$C_RST" "" "$C_GRN" "$BOX_V" "$C_RST"
}

sp_charset_label() {
    local s=""
    if (( CFG_CUSTOM_ONLY )); then s="custom-only"; else
        (( CFG_UPPER ))   && s+="A-Z "
        (( CFG_LOWER ))   && s+="a-z "
        (( CFG_DIGITS ))  && s+="0-9 "
        (( CFG_SYMBOLS )) && s+="!@# "
        [[ -n $CFG_CUSTOM_SET ]] && s+="+custom"
    fi
    (( CFG_EXCLUDE_SIMILAR )) && s+=" -similar"
    printf '%s' "${s% }"
}

sp_status_panel() {
    sp_clip_detect
    sp_box_top "STATUS"
    sp_box_text "Length: $CFG_LENGTH   Batch: $CFG_COUNT   Session passwords: ${#SP_SESSION[@]}" "$C_CYN"
    sp_box_text "Charset: $(sp_charset_label)" "$C_CYN"
    sp_box_text "Clipboard: ${SP_CLIP_TOOL:-not installed}   Auto-clear: ${CFG_CLIP_CLEAR}s" "$C_CYN"
    sp_box_bottom
    printf '\n'
}

sp_draw_menu() {
    sp_box_top "MAIN MENU"
    sp_box_item 1 "Generate Password"          "quick, uses defaults"
    sp_box_item 2 "Generate Multiple Passwords" "batch of up to $SP_COUNT_MAX"
    sp_box_item 3 "Custom Password Generator"  "pick every option"
    sp_box_item 4 "Password Strength Analyzer" "score & advice"
    sp_box_item 5 "Password Settings"          "defaults & profiles"
    sp_box_item 6 "Save / Export Passwords"    "TXT / CSV, chmod 600"
    sp_box_item 7 "About SHADOWPASS"           "version & security"
    sp_box_item 8 "Exit"                       "wipe session & quit"
    sp_box_bottom
    printf '\n'
}

# sp_colorize PASSWORD : letters white, digits cyan, symbols yellow
sp_colorize() {
    local pw=$1 i ch out=""
    if [[ -z $C_RST || ${#pw} -gt 128 ]]; then printf '%s' "$pw"; return; fi
    for (( i = 0; i < ${#pw}; i++ )); do
        ch=${pw:i:1}
        case $ch in
            [0-9]) out+="${C_CYN}${ch}" ;;
            [A-Za-z]) out+="${C_WHT}${ch}" ;;
            *) out+="${C_YEL}${ch}" ;;
        esac
    done
    printf '%s%s' "$out" "$C_RST"
}

# ------------------------------------------------------- configuration -------
declare -A SP_PROFILES=()
SP_CFG_FILE=""

sp_cfg_defaults() {
    CFG_LENGTH=16 CFG_COUNT=5
    CFG_UPPER=1 CFG_LOWER=1 CFG_DIGITS=1 CFG_SYMBOLS=1
    CFG_EXCLUDE_SIMILAR=0 CFG_CUSTOM_ONLY=0
    CFG_SYMBOL_SET='!@#$%^&*()-_=+[]{};:,.?'
    CFG_CUSTOM_SET=""
    CFG_CLIP_CLEAR=30 CFG_ANIMATIONS=1 CFG_LOGGING=1
    CFG_EXPORT_DIR="" CFG_EXPORT_FORMAT="txt"
}

sp_cfg_seed_profiles() {
    SP_PROFILES=()
    SP_PROFILES[max-security]='64|1|1|1|1|1|0|!@#$%^&*()-_=+[]{};:,.?'
    SP_PROFILES[wifi-key]='24|1|1|1|1|0|1|!@#$%^&*()-_=+[]{};:,.?'
    SP_PROFILES[website]='20|1|1|1|1|1|1|!@#$%^&*-_=+?'
}

# sp_cfg_set KEY VALUE : validate and assign CFG_<KEY>
sp_cfg_set() {
    local k=$1 v=$2
    case $k in
        LENGTH)        sp_valid_int "$v" "$SP_LEN_MIN" "$SP_LEN_MAX" || return 1; v=$SP_INT ;;
        COUNT)         sp_valid_int "$v" 1 "$SP_COUNT_MAX" || return 1; v=$SP_INT ;;
        CLIP_CLEAR)    sp_valid_int "$v" 0 3600 || return 1; v=$SP_INT ;;
        UPPER|LOWER|DIGITS|SYMBOLS|EXCLUDE_SIMILAR|CUSTOM_ONLY|ANIMATIONS|LOGGING)
                       [[ $v == 0 || $v == 1 ]] || return 1 ;;
        SYMBOL_SET)    sp_valid_charset "$v" 1 94 || return 1 ;;
        CUSTOM_SET)    [[ -z $v ]] || sp_valid_charset "$v" 1 128 || return 1 ;;
        EXPORT_DIR)    [[ $v != *[[:cntrl:]]* ]] || return 1 ;;
        EXPORT_FORMAT) [[ $v == txt || $v == csv ]] || return 1 ;;
        *) return 1 ;;
    esac
    printf -v "CFG_$k" '%s' "$v"
}

# sp_profile_valid VALUE : fields LENGTH|COUNT|U|L|D|S|EXCL|SYMBOLS
sp_profile_valid() {
    local len cnt u l d s x sym
    IFS='|' read -r len cnt u l d s x sym <<<"$1"   # SYMBOLS is last, so it may itself contain '|'
    sp_valid_int "$len" "$SP_LEN_MIN" "$SP_LEN_MAX" || return 1
    sp_valid_int "$cnt" 1 "$SP_COUNT_MAX" || return 1
    local f
    for f in "$u" "$l" "$d" "$s" "$x"; do [[ $f == 0 || $f == 1 ]] || return 1; done
    sp_valid_charset "$sym" 1 94 || return 1
    (( u + l + d + s > 0 )) || return 1
}

sp_profile_name_valid() { [[ ${1:-} =~ ^[A-Za-z0-9_-]{1,24}$ ]]; }

sp_profile_current() {
    printf '%s|%s|%s|%s|%s|%s|%s|%s' "$CFG_LENGTH" "$CFG_COUNT" "$CFG_UPPER" "$CFG_LOWER" \
        "$CFG_DIGITS" "$CFG_SYMBOLS" "$CFG_EXCLUDE_SIMILAR" "$CFG_SYMBOL_SET"
}

sp_profile_apply() {
    local len cnt u l d s x sym
    IFS='|' read -r len cnt u l d s x sym <<<"${SP_PROFILES[$1]}"
    CFG_LENGTH=$len CFG_COUNT=$cnt CFG_UPPER=$u CFG_LOWER=$l CFG_DIGITS=$d
    CFG_SYMBOLS=$s CFG_EXCLUDE_SIMILAR=$x CFG_SYMBOL_SET=$sym CFG_CUSTOM_ONLY=0
}

# The file is parsed line by line and NEVER sourced/eval'd.
sp_cfg_load() {
    local line key val
    [[ -r $SP_CFG_FILE ]] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%$'\r'}
        [[ -z $line || $line == \#* ]] && continue
        if [[ $line != *=* ]]; then sp_log WARN "config: malformed line ignored"; continue; fi
        key=${line%%=*}
        val=${line#*=}
        key=${key//[[:space:]]/}
        if [[ $key == PROFILE.* ]]; then
            if sp_profile_name_valid "${key#PROFILE.}" && sp_profile_valid "$val"; then
                SP_PROFILES[${key#PROFILE.}]=$val
            else
                sp_log WARN "config: invalid profile ignored"
            fi
            continue
        fi
        sp_cfg_set "$key" "$val" || sp_log WARN "config: invalid value for '${key:0:20}' ignored"
    done <"$SP_CFG_FILE"
    return 0
}

sp_cfg_save() {
    local tmp name k
    tmp=$(umask 077; mktemp "$SP_CFG_FILE.XXXXXX") || { sp_err "Cannot write configuration."; return 1; }
    {
        printf '# SHADOWPASS configuration (written by the Settings menu)\n'
        printf '# See the project config/settings.conf for documentation of each key.\n'
        for k in LENGTH COUNT UPPER LOWER DIGITS SYMBOLS EXCLUDE_SIMILAR SYMBOL_SET CUSTOM_SET \
                 CUSTOM_ONLY CLIP_CLEAR ANIMATIONS LOGGING EXPORT_DIR EXPORT_FORMAT; do
            printf '%s=%s\n' "$k" "$(eval "printf '%s' \"\$CFG_$k\"")"
        done
        printf '\n'
        while IFS= read -r name; do
            [[ -n $name ]] && printf 'PROFILE.%s=%s\n' "$name" "${SP_PROFILES[$name]}"
        done < <(printf '%s\n' "${!SP_PROFILES[@]}" | sort)
    } >"$tmp" || { rm -f -- "$tmp"; sp_err "Cannot write configuration."; return 1; }
    chmod 600 "$tmp"
    mv -f -- "$tmp" "$SP_CFG_FILE" || { rm -f -- "$tmp"; sp_err "Cannot save configuration."; return 1; }
    sp_log INFO "configuration saved"
}

# Snapshot / restore of the generation settings (used by the Custom generator).
SP_CFG_KEYS=(LENGTH COUNT UPPER LOWER DIGITS SYMBOLS EXCLUDE_SIMILAR SYMBOL_SET CUSTOM_SET CUSTOM_ONLY)
sp_cfg_snapshot() { local k; for k in "${SP_CFG_KEYS[@]}"; do eval "SNAP_$k=\$CFG_$k"; done; }
sp_cfg_restore()  { local k; for k in "${SP_CFG_KEYS[@]}"; do eval "CFG_$k=\$SNAP_$k"; done; }

# Resolve data directory: the install dir if writable, else ~/.shadowpass
sp_init_dirs() {
    if [[ -n ${SHADOWPASS_HOME:-} ]]; then
        SP_DATA=$SHADOWPASS_HOME
    elif [[ -w $SP_ROOT/config && -w $SP_ROOT ]]; then
        SP_DATA=$SP_ROOT
    else
        SP_DATA=$HOME/.shadowpass
    fi
    mkdir -p -m 700 -- "$SP_DATA/config" "$SP_DATA/output" "$SP_DATA/logs" 2>/dev/null || {
        sp_err "Cannot create data directory $SP_DATA"; return 1; }
    SP_CFG_FILE=$SP_DATA/config/settings.conf
    SP_CFG_FRESH=0
    if [[ ! -e $SP_CFG_FILE ]]; then
        SP_CFG_FRESH=1
        if [[ -r $SP_ROOT/config/settings.conf && $SP_DATA != "$SP_ROOT" ]]; then
            ( umask 077; cp -- "$SP_ROOT/config/settings.conf" "$SP_CFG_FILE" ) 2>/dev/null
        fi
    fi
}

sp_preflight() {
    local missing=() c
    for c in od tr head awk mktemp chmod date sort stat readlink mv; do
        command -v "$c" >/dev/null 2>&1 || missing+=("$c")
    done
    if (( ${#missing[@]} )); then
        sp_err "Missing required tools: ${missing[*]}"
        printf '    Install with: sudo apt update && sudo apt install -y coreutils gawk\n' >&2
        return 1
    fi
    if [[ ! -r /dev/urandom ]] && ! command -v openssl >/dev/null 2>&1; then
        sp_err "No secure random source available (/dev/urandom or openssl)."
        return 1
    fi
    return 0
}

# ----------------------------------------------------------- generation UI ---
SP_LAST_LEN=16
SP_LAST_COUNT=1

sp_run_generation() {
    SP_LAST_LEN=$1
    SP_LAST_COUNT=$2
    if ! sp_build_charset "$1"; then sp_err "$SP_ERR"; return 1; fi
    sp_loading "Gathering entropy from ${SP_RNG_NAME}..." 10
    if ! sp_generate_batch "$2" "$1"; then
        sp_err "${SP_ERR:-Generation failed.}"
        sp_log ERROR "generation failed: ${SP_ERR:-unknown}"
        return 1
    fi
    sp_log INFO "generated count=$2 length=$1 charset_size=${#SP_CHARSET}"
    return 0
}

sp_show_batch() {
    local i n=${#SP_BATCH[@]} pw
    sp_section "GENERATED PASSWORD$( (( n > 1 )) && printf 'S')"
    for (( i = 0; i < n; i++ )); do
        pw=${SP_BATCH[i]}
        sp_analyze "$pw"
        printf '  %s%3d%s  %s%-11s%s  ' "$C_DIM" $(( i + 1 )) "$C_RST" "$(sp_rating_color "$SP_S_RATING")" "$SP_S_RATING" "$C_RST"
        sp_colorize "$pw"
        printf '\n'
    done
    printf '\n  %sLength %d | charset %d symbols | ~%d bits of entropy%s\n' \
        "$C_DIM" "$SP_LAST_LEN" "${#SP_CHARSET}" "$(( SP_LAST_LEN * $(sp_log2_of "${#SP_CHARSET}") / 1000 ))" "$C_RST"
}

sp_log2_of() { sp_strength_init; printf '%s' "${SP_LOG2[$1]}"; }

sp_pick_index() { # PROMPT -> SP_ANS (1-based index into SP_BATCH)
    local n=${#SP_BATCH[@]}
    if (( n == 1 )); then SP_ANS=1; return 0; fi
    sp_ask_int "$1 (1-$n)" 1 1 "$n"
}

sp_post_actions() {
    local ch
    while true; do
        printf '\n  %s[C]%s Copy  %s[A]%s Analyze  %s[S]%s Save/Export  %s[R]%s Regenerate  %s[Enter]%s Back\n' \
            "$C_BCYN" "$C_RST" "$C_BCYN" "$C_RST" "$C_BCYN" "$C_RST" "$C_BCYN" "$C_RST" "$C_BCYN" "$C_RST"
        sp_ask "Action"
        ch=${SP_ANS,,}
        case $ch in
            c) sp_pick_index "Copy which password"; sp_clip_copy "${SP_BATCH[SP_ANS-1]}" ;;
            a) sp_pick_index "Analyze which password"; sp_strength_report "${SP_BATCH[SP_ANS-1]}" ;;
            s) sp_export_menu ;;
            r) if sp_run_generation "$SP_LAST_LEN" "$SP_LAST_COUNT"; then
                   sp_screen_header; sp_show_batch
               fi ;;
            ""|b|q|back) return 0 ;;
            *) sp_err "Unknown action '$ch'." ;;
        esac
    done
}

sp_flow_generate() {
    sp_screen_header
    sp_run_generation "$CFG_LENGTH" 1 || { sp_pause; return; }
    sp_show_batch
    sp_post_actions
}

sp_flow_multiple() {
    local len cnt
    sp_screen_header
    sp_section "GENERATE MULTIPLE PASSWORDS"
    sp_ask_int "Password length ($SP_LEN_MIN-$SP_LEN_MAX)" "$CFG_LENGTH" "$SP_LEN_MIN" "$SP_LEN_MAX"; len=$SP_ANS
    sp_ask_int "How many passwords (1-$SP_COUNT_MAX)" "$CFG_COUNT" 1 "$SP_COUNT_MAX"; cnt=$SP_ANS
    printf '\n'
    sp_run_generation "$len" "$cnt" || { sp_pause; return; }
    sp_screen_header
    sp_show_batch
    sp_post_actions
}

sp_flow_custom() {
    local len cnt
    sp_cfg_snapshot
    sp_screen_header
    sp_section "CUSTOM PASSWORD GENERATOR"
    printf '  %sThese choices apply to this run only; use Settings [5] to make them permanent.%s\n\n' "$C_DIM" "$C_RST"
    sp_ask_int "Password length ($SP_LEN_MIN-$SP_LEN_MAX)" "$CFG_LENGTH" "$SP_LEN_MIN" "$SP_LEN_MAX"; len=$SP_ANS
    sp_ask_int "How many passwords (1-$SP_COUNT_MAX)" "$CFG_COUNT" 1 "$SP_COUNT_MAX"; cnt=$SP_ANS

    CFG_CUSTOM_SET="" CFG_CUSTOM_ONLY=0
    while true; do
        sp_ask "Custom characters to include (blank = none)" ""
        if [[ -z $SP_ANS ]]; then break; fi
        if sp_valid_charset "$SP_ANS" 1 128; then CFG_CUSTOM_SET=$SP_ANS; break; fi
        sp_err "Custom characters must be printable ASCII without spaces (max 128)."
    done
    if [[ -n $CFG_CUSTOM_SET ]] && sp_ask_yn "Use ONLY the custom characters?" n; then
        CFG_CUSTOM_ONLY=1
    else
        sp_ask_yn "Include uppercase letters (A-Z)?" "$( ((CFG_UPPER)) && echo y || echo n)" && CFG_UPPER=1 || CFG_UPPER=0
        sp_ask_yn "Include lowercase letters (a-z)?" "$( ((CFG_LOWER)) && echo y || echo n)" && CFG_LOWER=1 || CFG_LOWER=0
        sp_ask_yn "Include numbers (0-9)?"           "$( ((CFG_DIGITS)) && echo y || echo n)" && CFG_DIGITS=1 || CFG_DIGITS=0
        if sp_ask_yn "Include special characters?"   "$( ((CFG_SYMBOLS)) && echo y || echo n)"; then
            CFG_SYMBOLS=1
            while true; do
                sp_ask "Special characters to use" "$CFG_SYMBOL_SET"
                if sp_valid_charset "$SP_ANS" 1 94; then CFG_SYMBOL_SET=$SP_ANS; break; fi
                sp_err "Use printable ASCII without spaces (max 94 characters)."
            done
        else
            CFG_SYMBOLS=0
        fi
    fi
    sp_ask_yn "Exclude similar characters (O 0 I l 1 |)?" "$( ((CFG_EXCLUDE_SIMILAR)) && echo y || echo n)" \
        && CFG_EXCLUDE_SIMILAR=1 || CFG_EXCLUDE_SIMILAR=0

    printf '\n'
    if sp_run_generation "$len" "$cnt"; then
        sp_screen_header
        sp_show_batch
        if (( ${#SP_CHARSET} < 16 )); then
            sp_warn "Small character set (${#SP_CHARSET} symbols): use a longer password to compensate."
        fi
        sp_post_actions
    else
        sp_pause
    fi
    sp_cfg_restore
}

# ------------------------------------------------------------ settings UI ----
sp_onoff() { (( $1 )) && printf '%sON %s' "$C_BGRN" "$C_RST" || printf '%sOFF%s' "$C_RED" "$C_RST"; }

sp_toggle() { # KEY : refuses to switch off the last character type
    local cur
    eval "cur=\$CFG_$1"
    if (( cur )); then
        if [[ $1 =~ ^(UPPER|LOWER|DIGITS|SYMBOLS)$ ]] && (( CFG_UPPER + CFG_LOWER + CFG_DIGITS + CFG_SYMBOLS == 1 )) && [[ -z $CFG_CUSTOM_SET ]]; then
            sp_err "At least one character type must stay enabled."; sp_pause; return 1
        fi
        printf -v "CFG_$1" '%s' 0
    else
        printf -v "CFG_$1" '%s' 1
    fi
}

sp_profiles_menu() {
    local c name i names pl pc pu pL pd ps px psym
    while true; do
        sp_screen_header
        sp_section "GENERATION PROFILES"
        mapfile -t names < <(printf '%s\n' "${!SP_PROFILES[@]}" | sort)
        if (( ${#names[@]} == 0 )) || [[ -z ${names[0]} ]]; then
            names=()
            printf '  %sNo profiles saved.%s\n' "$C_DIM" "$C_RST"
        fi
        for (( i = 0; i < ${#names[@]}; i++ )); do
            IFS='|' read -r pl pc pu pL pd ps px psym <<<"${SP_PROFILES[${names[i]}]}"
            printf '  %s[%d]%s %-16s length %-3s x%-3s U%s L%s D%s S%s excl-similar:%s\n' "$C_BCYN" $((i+1)) "$C_RST" \
                "${names[i]}" "$pl" "$pc" "$pu" "$pL" "$pd" "$ps" "$px"
        done
        printf '\n  %s[L]%s Load a profile   %s[S]%s Save current settings as profile   %s[D]%s Delete   %s[0]%s Back\n\n' \
            "$C_BCYN" "$C_RST" "$C_BCYN" "$C_RST" "$C_BCYN" "$C_RST" "$C_BCYN" "$C_RST"
        sp_ask "Choice" "0"
        c=${SP_ANS,,}
        case $c in
            l)
                (( ${#names[@]} )) || { sp_err "No profiles to load."; sp_pause; continue; }
                sp_ask_int "Profile number" 1 1 "${#names[@]}"
                sp_profile_apply "${names[SP_ANS-1]}"
                sp_cfg_save && sp_ok "Profile '${names[SP_ANS-1]}' loaded and set as the default."
                sp_pause ;;
            s)
                sp_ask "Profile name (letters, digits, - _ ; max 24)"
                if ! sp_profile_name_valid "$SP_ANS"; then sp_err "Invalid profile name."; sp_pause; continue; fi
                name=$SP_ANS
                if [[ -n ${SP_PROFILES[$name]+x} ]] && ! sp_ask_yn "Profile '$name' exists. Overwrite?" n; then continue; fi
                SP_PROFILES[$name]=$(sp_profile_current)
                sp_cfg_save && sp_ok "Profile '$name' saved."
                sp_pause ;;
            d)
                (( ${#names[@]} )) || { sp_err "No profiles to delete."; sp_pause; continue; }
                sp_ask_int "Profile number to delete" 1 1 "${#names[@]}"
                name=${names[SP_ANS-1]}
                if sp_ask_yn "Delete profile '$name'?" n; then
                    unset 'SP_PROFILES[$name]'
                    sp_cfg_save && sp_ok "Profile deleted."
                    sp_pause
                fi ;;
            0|"") return 0 ;;
            *) sp_err "Invalid choice."; sp_pause ;;
        esac
    done
}

sp_settings_menu() {
    local c
    while true; do
        sp_screen_header
        sp_section "PASSWORD SETTINGS"
        printf '  %s[1]%s  Default length ............ %s%s%s\n' "$C_BCYN" "$C_RST" "$C_WHT" "$CFG_LENGTH" "$C_RST"
        printf '  %s[2]%s  Passwords per batch ....... %s%s%s\n' "$C_BCYN" "$C_RST" "$C_WHT" "$CFG_COUNT" "$C_RST"
        printf '  %s[3]%s  Uppercase letters ......... %s\n' "$C_BCYN" "$C_RST" "$(sp_onoff "$CFG_UPPER")"
        printf '  %s[4]%s  Lowercase letters ......... %s\n' "$C_BCYN" "$C_RST" "$(sp_onoff "$CFG_LOWER")"
        printf '  %s[5]%s  Numbers ................... %s\n' "$C_BCYN" "$C_RST" "$(sp_onoff "$CFG_DIGITS")"
        printf '  %s[6]%s  Special characters ........ %s\n' "$C_BCYN" "$C_RST" "$(sp_onoff "$CFG_SYMBOLS")"
        printf '  %s[7]%s  Exclude similar (O 0 I l 1 |) %s\n' "$C_BCYN" "$C_RST" "$(sp_onoff "$CFG_EXCLUDE_SIMILAR")"
        printf '  %s[8]%s  Custom symbols ............ %s%s%s\n' "$C_BCYN" "$C_RST" "$C_YEL" "$CFG_SYMBOL_SET" "$C_RST"
        printf '  %s[9]%s  Extra custom characters ... %s%s%s\n' "$C_BCYN" "$C_RST" "$C_YEL" "${CFG_CUSTOM_SET:-(none)}" "$C_RST"
        printf '  %s[10]%s Clipboard auto-clear ...... %s%ss%s\n' "$C_BCYN" "$C_RST" "$C_WHT" "$CFG_CLIP_CLEAR" "$C_RST"
        printf '  %s[11]%s Animations ................ %s\n' "$C_BCYN" "$C_RST" "$(sp_onoff "$CFG_ANIMATIONS")"
        printf '  %s[12]%s Logging (no passwords) .... %s\n' "$C_BCYN" "$C_RST" "$(sp_onoff "$CFG_LOGGING")"
        printf '  %s[13]%s Export defaults ........... %s%s, %s%s\n' "$C_BCYN" "$C_RST" "$C_WHT" "${CFG_EXPORT_DIR:-$SP_DATA/output}" "$CFG_EXPORT_FORMAT" "$C_RST"
        printf '  %s[14]%s Profiles\n' "$C_BCYN" "$C_RST"
        printf '  %s[15]%s Reset everything to defaults\n' "$C_BCYN" "$C_RST"
        printf '  %s[0]%s  Back\n\n' "$C_BCYN" "$C_RST"
        sp_ask "Choice" "0"
        c=$SP_ANS
        case $c in
            1) sp_ask_int "Default length ($SP_LEN_MIN-$SP_LEN_MAX)" "$CFG_LENGTH" "$SP_LEN_MIN" "$SP_LEN_MAX"; CFG_LENGTH=$SP_ANS ;;
            2) sp_ask_int "Passwords per batch (1-$SP_COUNT_MAX)" "$CFG_COUNT" 1 "$SP_COUNT_MAX"; CFG_COUNT=$SP_ANS ;;
            3) sp_toggle UPPER ;;
            4) sp_toggle LOWER ;;
            5) sp_toggle DIGITS ;;
            6) sp_toggle SYMBOLS ;;
            7) sp_toggle EXCLUDE_SIMILAR ;;
            8) while true; do
                   sp_ask "Special characters (printable ASCII, no spaces)" "$CFG_SYMBOL_SET"
                   if sp_valid_charset "$SP_ANS" 1 94; then CFG_SYMBOL_SET=$SP_ANS; break; fi
                   sp_err "Invalid symbol set."
               done ;;
            9) while true; do
                   sp_ask "Extra custom characters (type - to clear)" "${CFG_CUSTOM_SET:--}"
                   if [[ $SP_ANS == "-" ]]; then CFG_CUSTOM_SET=""; CFG_CUSTOM_ONLY=0; break; fi
                   if sp_valid_charset "$SP_ANS" 1 128; then CFG_CUSTOM_SET=$SP_ANS; break; fi
                   sp_err "Invalid characters."
               done
               if [[ -n $CFG_CUSTOM_SET ]]; then
                   if sp_ask_yn "Use ONLY these characters?" "$( ((CFG_CUSTOM_ONLY)) && echo y || echo n)"; then CFG_CUSTOM_ONLY=1; else CFG_CUSTOM_ONLY=0; fi
               fi ;;
            10) sp_ask_int "Clipboard auto-clear seconds (0 = never)" "$CFG_CLIP_CLEAR" 0 3600; CFG_CLIP_CLEAR=$SP_ANS ;;
            11) sp_toggle ANIMATIONS; SP_ANIM=$(( SP_TTY && CFG_ANIMATIONS )) ;;
            12) sp_toggle LOGGING ;;
            13) while true; do
                    sp_ask "Default export directory" "${CFG_EXPORT_DIR:-$SP_DATA/output}"
                    sp_cfg_set EXPORT_DIR "$SP_ANS" && break
                    sp_err "Invalid directory."
                done
                while true; do
                    sp_ask "Default export format (txt/csv)" "$CFG_EXPORT_FORMAT"
                    sp_cfg_set EXPORT_FORMAT "${SP_ANS,,}" && break
                    sp_err "Enter txt or csv."
                done ;;
            14) sp_profiles_menu; continue ;;
            15) if sp_ask_yn "Reset all settings and profiles to defaults?" n; then
                    sp_cfg_defaults; sp_cfg_seed_profiles
                    SP_ANIM=$(( SP_TTY && CFG_ANIMATIONS ))
                    sp_ok "Defaults restored."; sp_pause
                else continue; fi ;;
            0|"") return 0 ;;
            *) sp_err "Invalid choice."; sp_pause; continue ;;
        esac
        sp_cfg_save
    done
}

# ------------------------------------------------------------------- about ---
sp_about() {
    sp_screen_header
    sp_section "ABOUT $SP_NAME"
    printf '  %sVersion%s      %s\n' "$C_BCYN" "$C_RST" "$SP_VERSION"
    printf '  %sPurpose%s      Offline, cryptographically secure password generator for Kali Linux\n' "$C_BCYN" "$C_RST"
    printf '  %sRandomness%s   %s (rejection sampling, no modulo bias), Fisher-Yates shuffle\n' "$C_BCYN" "$C_RST" "$SP_RNG_NAME"
    printf '  %sData dir%s     %s\n' "$C_BCYN" "$C_RST" "$SP_DATA"
    printf '  %sLicense%s      MIT\n\n' "$C_BCYN" "$C_RST"
    printf '  %sSecurity notes%s\n' "$C_BGRN" "$C_RST"
    printf '   - Bash $RANDOM is never used for password material.\n'
    printf '   - Passwords are held in memory for this session only and wiped on exit.\n'
    printf '   - Logs record events (counts, lengths) but never password values.\n'
    printf '   - Exports are chmod 600 and never overwrite without confirmation.\n'
    printf '   - Nothing is ever sent over a network.\n'
    sp_pause
}

# -------------------------------------------------------------- exit/clean ---
SP_CLEANED=0
sp_cleanup() {
    (( SP_CLEANED )) && return 0
    SP_CLEANED=1
    sp_session_wipe
    (( SP_TTY )) && printf '\033[?25h'
    return 0
}

sp_quit() {
    local code=${1:-0}
    sp_cleanup
    if (( SP_TTY )); then printf '\n  %s[+]%s Session wiped. Stay safe.\n' "$C_BGRN" "$C_RST"; fi
    exit "$code"
}

# ---------------------------------------------------------------- main menu --
sp_main_menu() {
    local choice
    while true; do
        sp_screen_header
        sp_status_panel
        sp_draw_menu
        sp_ask "Select an option [1-8]"
        choice=$SP_ANS
        case $choice in
            1) sp_flow_generate ;;
            2) sp_flow_multiple ;;
            3) sp_flow_custom ;;
            4) sp_strength_menu ;;
            5) sp_settings_menu ;;
            6) sp_screen_header; sp_export_menu; sp_pause ;;
            7) sp_about ;;
            8|q|Q|exit) sp_quit 0 ;;
            "") ;;
            *) sp_err "Invalid option '$choice'. Choose 1-8."; sleep 1 ;;
        esac
    done
}

# ---------------------------------------------------------------- CLI mode ---
sp_usage() {
    cat <<EOF
$SP_NAME $SP_VERSION - secure password generator

Usage: $(basename "$SP_SELF") [options]
  (no options)           start the interactive dashboard

  -l, --length N         password length ($SP_LEN_MIN-$SP_LEN_MAX)
  -n, --count N          number of passwords (1-$SP_COUNT_MAX)
  -c, --classes STR      character types: any of u l d s  (e.g. uld = no symbols)
  -s, --symbols SET      special characters to use
  -x, --exclude-similar  drop look-alike characters (O 0 I l 1 |)
      --profile NAME     start from a saved profile
      --rate             print strength rating after each password (tab separated)
      --copy             copy the first password to the clipboard
      --analyze          read one password from stdin and print an analysis
      --menu             force the interactive dashboard
      --no-color         disable colours
  -V, --version          print version
  -h, --help             this help

Examples:
  $(basename "$SP_SELF") -l 24 -n 3
  $(basename "$SP_SELF") -l 32 -c uld -x
  printf '%s' 'Tr0ub4dor&3' | $(basename "$SP_SELF") --analyze
EOF
}

sp_cli_die() { sp_err "$1"; printf "Try '%s --help'.\n" "$(basename "$SP_SELF")" >&2; exit 2; }

sp_cli() {
    local len=$CFG_LENGTH cnt=$CFG_COUNT do_copy=0 do_rate=0 do_analyze=0 force_menu=0 classes="" pw p
    while (( $# )); do
        case $1 in
            -l|--length)  [[ $# -ge 2 ]] || sp_cli_die "$1 needs a value"
                          sp_valid_int "$2" "$SP_LEN_MIN" "$SP_LEN_MAX" || sp_cli_die "length must be $SP_LEN_MIN-$SP_LEN_MAX"
                          len=$SP_INT; shift 2 ;;
            -n|--count)   [[ $# -ge 2 ]] || sp_cli_die "$1 needs a value"
                          sp_valid_int "$2" 1 "$SP_COUNT_MAX" || sp_cli_die "count must be 1-$SP_COUNT_MAX"
                          cnt=$SP_INT; shift 2 ;;
            -c|--classes) [[ $# -ge 2 ]] || sp_cli_die "$1 needs a value"
                          [[ $2 =~ ^[ulds]+$ ]] || sp_cli_die "classes may only contain u, l, d, s"
                          classes=$2; shift 2 ;;
            -s|--symbols) [[ $# -ge 2 ]] || sp_cli_die "$1 needs a value"
                          sp_valid_charset "$2" 1 94 || sp_cli_die "invalid symbol set"
                          CFG_SYMBOL_SET=$2; shift 2 ;;
            -x|--exclude-similar) CFG_EXCLUDE_SIMILAR=1; shift ;;
            --profile)    [[ $# -ge 2 ]] || sp_cli_die "$1 needs a value"
                          [[ -n ${SP_PROFILES[$2]+x} ]] || sp_cli_die "unknown profile '$2'"
                          sp_profile_apply "$2"; len=$CFG_LENGTH; cnt=$CFG_COUNT; shift 2 ;;
            --rate)       do_rate=1; shift ;;
            --copy)       do_copy=1; shift ;;
            --analyze)    do_analyze=1; shift ;;
            --menu)       force_menu=1; shift ;;
            --no-color)   C_RST="" C_BOLD="" C_DIM="" C_GRN="" C_BGRN="" C_CYN="" C_BCYN="" C_RED="" C_YEL="" C_WHT=""; shift ;;
            -V|--version) printf '%s %s\n' "$SP_NAME" "$SP_VERSION"; exit 0 ;;
            -h|--help)    sp_usage; exit 0 ;;
            *)            sp_cli_die "unknown option '$1'" ;;
        esac
    done
    (( force_menu )) && return 10

    if (( do_analyze )); then
        IFS= read -r pw || sp_cli_die "no password received on stdin"
        [[ -n $pw ]] || sp_cli_die "empty password"
        sp_strength_report "$pw"
        exit 0
    fi

    if [[ -n $classes ]]; then
        CFG_UPPER=0 CFG_LOWER=0 CFG_DIGITS=0 CFG_SYMBOLS=0 CFG_CUSTOM_ONLY=0
        [[ $classes == *u* ]] && CFG_UPPER=1
        [[ $classes == *l* ]] && CFG_LOWER=1
        [[ $classes == *d* ]] && CFG_DIGITS=1
        [[ $classes == *s* ]] && CFG_SYMBOLS=1
    fi

    SP_ANIM=0
    sp_generate_batch "$cnt" "$len" || { sp_err "$SP_ERR"; sp_log ERROR "cli generation failed: $SP_ERR"; exit 1; }
    sp_log INFO "cli generated count=$cnt length=$len"
    for pw in "${SP_BATCH[@]}"; do
        if (( do_rate )); then sp_analyze "$pw"; printf '%s\t%s\n' "$pw" "$SP_S_RATING"; else printf '%s\n' "$pw"; fi
    done
    if (( do_copy )); then
        sp_clip_copy "${SP_BATCH[0]}" >&2 || { sp_session_wipe; exit 1; }
    fi
    sp_session_wipe
    exit 0
}

# --------------------------------------------------------------------- main --
main() {
    sp_setup_terminal
    sp_preflight || exit 1
    sp_init_dirs || exit 1
    sp_cfg_defaults
    sp_cfg_seed_profiles
    # A saved/shipped config file wins (including its profile list); with no file the seeded profiles remain.
    if [[ -r $SP_CFG_FILE ]]; then SP_PROFILES=(); sp_cfg_load; fi
    if (( ${#SP_PROFILES[@]} == 0 && SP_CFG_FRESH )); then sp_cfg_seed_profiles; fi
    SP_ANIM=$(( SP_TTY && CFG_ANIMATIONS ))

    trap 'sp_quit 130' INT TERM
    trap sp_cleanup EXIT

    if (( $# > 0 )); then
        sp_cli "$@"            # exits unless --menu was given
    fi
    sp_log INFO "session started"
    sp_main_menu
}

if [[ -z ${SHADOWPASS_SOURCE_ONLY:-} ]]; then
    main "$@"
fi
