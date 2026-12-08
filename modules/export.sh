#!/usr/bin/env bash
# =============================================================================
# SHADOWPASS - modules/export.sh
# Save / export passwords as TXT or CSV.
#
#   * files are created with umask 077 and chmod 600 (owner read/write only)
#   * existing files are never overwritten without explicit confirmation
#   * every record carries a timestamp
#
#   sp_export_write FORMAT PATH START_INDEX OVERWRITE(0|1)
#       returns 0 ok, 2 file exists (and OVERWRITE=0), 1 other error (SP_ERR)
#   sp_export_menu                    interactive flow for menu [6]
# =============================================================================

# CSV field: wrap in quotes, double embedded quotes.
_sp_csv_field() {
    local s=${1//\"/\"\"}
    printf '"%s"' "$s"
}

# sp_expand_path PATH : expand a leading ~ -> SP_CLEAN
sp_expand_path() {
    local p=$1
    case $p in
        "~")   p=$HOME ;;
        "~/"*) p=$HOME/${p:2} ;;
    esac
    SP_CLEAN=$p
}

sp_export_write() {
    local fmt=$1 path=$2 start=${3:-0} overwrite=${4:-0}
    local dir=${path%/*} tmp i n=${#SP_SESSION[@]} pw ts

    SP_ERR=""
    [[ $fmt == txt || $fmt == csv ]] || { SP_ERR="Format must be txt or csv."; return 1; }
    (( n > start )) || { SP_ERR="No passwords to export."; return 1; }
    [[ -d $dir && -w $dir ]] || { SP_ERR="Directory '$dir' does not exist or is not writable."; return 1; }
    if [[ -e $path || -L $path ]] && [[ $overwrite != 1 ]]; then
        SP_ERR="File already exists."
        return 2
    fi

    tmp=$(umask 077; mktemp "$path.XXXXXX" 2>/dev/null) || { SP_ERR="Cannot create file in '$dir'."; return 1; }
    chmod 600 "$tmp" 2>/dev/null

    {
        printf -v ts '%(%Y-%m-%d %H:%M:%S)T' -1
        if [[ $fmt == csv ]]; then
            printf 'index,timestamp,length,strength,password\r\n'
        else
            printf '# SHADOWPASS export - %s\n' "$ts"
            printf '# WARNING: plaintext passwords. Keep this file private, delete it when done.\n'
            printf '# index | timestamp | strength | password\n'
        fi
        for (( i = start; i < n; i++ )); do
            pw=${SP_SESSION[i]}
            sp_analyze "$pw"
            if [[ $fmt == csv ]]; then
                printf '%d,%s,%d,%s,%s\r\n' $(( i - start + 1 )) "${SP_SESSION_TS[i]}" "${#pw}" \
                    "$SP_S_RATING" "$(_sp_csv_field "$pw")"
            else
                printf '%d | %s | %s | %s\n' $(( i - start + 1 )) "${SP_SESSION_TS[i]}" "$SP_S_RATING" "$pw"
            fi
        done
    } >"$tmp" 2>/dev/null || { rm -f -- "$tmp"; SP_ERR="Write failed (disk full?)."; return 1; }

    if [[ $overwrite == 1 ]]; then
        mv -f -- "$tmp" "$path" || { rm -f -- "$tmp"; SP_ERR="Could not replace '$path'."; return 1; }
    else
        # -n: never clobber, even if the file appeared since the check above
        mv -n -- "$tmp" "$path" || { rm -f -- "$tmp"; SP_ERR="Could not create '$path'."; return 1; }
        if [[ -e $tmp ]]; then rm -f -- "$tmp"; SP_ERR="File already exists."; return 2; fi
    fi
    chmod 600 "$path" 2>/dev/null
    return 0
}

# Interactive flow
sp_export_menu() {
    local scope=1 start fmt dir name path rc created
    local def_dir=${CFG_EXPORT_DIR:-$SP_DATA/output}
    [[ -n $def_dir ]] || def_dir=$SP_DATA/output
    printf '\n'
    sp_section "SAVE / EXPORT PASSWORDS"

    if (( ${#SP_SESSION[@]} == 0 )); then
        sp_warn "No passwords generated in this session yet."
        if sp_ask_yn "Generate a batch now with the current settings?" y; then
            sp_run_generation "$CFG_LENGTH" "$CFG_COUNT" || { sp_pause; return 1; }
        else
            return 0
        fi
    fi

    start=$SP_BATCH_START
    if (( SP_BATCH_START > 0 )); then
        printf '  %s[1]%s Last batch only   (%d password(s))\n' "$C_BCYN" "$C_RST" $(( ${#SP_SESSION[@]} - SP_BATCH_START ))
        printf '  %s[2]%s Whole session     (%d password(s))\n' "$C_BCYN" "$C_RST" "${#SP_SESSION[@]}"
        sp_ask "Export which?" "1"
        case $SP_ANS in
            2) start=0 ;;
            1) start=$SP_BATCH_START ;;
            *) sp_err "Invalid choice."; return 1 ;;
        esac
    fi

    while true; do
        sp_ask "Format (txt/csv)" "$CFG_EXPORT_FORMAT"
        fmt=${SP_ANS,,}
        [[ $fmt == txt || $fmt == csv ]] && break
        sp_err "Please enter txt or csv."
    done

    while true; do
        sp_ask "Output directory" "$def_dir"
        sp_expand_path "$SP_ANS"
        dir=$SP_CLEAN
        if [[ $dir == *[[:cntrl:]]* || -z $dir ]]; then sp_err "Invalid directory."; continue; fi
        if [[ ! -d $dir ]]; then
            if sp_ask_yn "'$dir' does not exist. Create it?" y; then
                if mkdir -p -m 700 -- "$dir" 2>/dev/null; then created=1; else sp_err "Cannot create '$dir'."; continue; fi
            else
                continue
            fi
        fi
        [[ -w $dir ]] || { sp_err "'$dir' is not writable."; continue; }
        dir=$(cd -- "$dir" && pwd -P)
        break
    done

    local ts_name
    printf -v ts_name '%(%Y%m%d_%H%M%S)T' -1
    while true; do
        sp_ask "File name" "shadowpass_${ts_name}.${fmt}"
        name=$SP_ANS
        if [[ ! $name =~ ^[A-Za-z0-9._-]{1,100}$ || $name == "." || $name == ".." ]]; then
            sp_err "File name may contain only letters, digits, '.', '_' and '-'."
            continue
        fi
        [[ $name == *."$fmt" ]] || name+=".$fmt"
        path=$dir/$name
        if [[ -e $path || -L $path ]]; then
            sp_warn "'$path' already exists."
            if sp_ask_yn "Overwrite it?" n; then
                sp_export_write "$fmt" "$path" "$start" 1; rc=$?
            else
                continue
            fi
        else
            sp_export_write "$fmt" "$path" "$start" 0; rc=$?
        fi
        break
    done

    case $rc in
        0)
            sp_ok "Saved: $path"
            sp_info "Permissions: $(stat -c '%a (%U)' "$path" 2>/dev/null) - owner-only access."
            sp_warn "The file contains plaintext passwords. Protect it and delete it when finished."
            sp_log INFO "export written fmt=$fmt file=$name count=$(( ${#SP_SESSION[@]} - start ))" ;;
        2) sp_err "File already exists - nothing was written." ;;
        *) sp_err "$SP_ERR"; sp_log ERROR "export failed: $SP_ERR" ;;
    esac
    return "$rc"
}
