#!/usr/bin/env bash
# =============================================================================
# SHADOWPASS - modules/strength.sh
# Password strength analysis.
#
# Model: entropy = length * log2(pool size)  minus penalties for repeated
# characters, ascending/descending sequences and common words/keyboard walks.
# Ratings: <40 bits WEAK, <60 MODERATE, <80 STRONG, >=80 VERY STRONG.
# Short passwords are capped (under 8 chars: WEAK, under 12: MODERATE).
#
# sp_analyze PASSWORD sets:
#   SP_S_LEN SP_S_POOL SP_S_BITS (integer bits) SP_S_BITS_M (millibits)
#   SP_S_RATING SP_S_SCORE (0-100) SP_S_CLASSES (e.g. "ULDS") SP_S_TIPS[]
# =============================================================================

SP_LOG2=()                 # SP_LOG2[n] = floor(log2(n) * 1000)
SP_S_LEN=0 SP_S_POOL=0 SP_S_BITS=0 SP_S_BITS_M=0 SP_S_SCORE=0
SP_S_RATING="WEAK" SP_S_CLASSES=""
SP_S_TIPS=()

SP_COMMON=(password passwd pass admin root login welcome letmein qwerty asdfgh asdf
           zxcvbn qazwsx 1qaz2wsx 1234 0000 1111 iloveyou monkey dragon master
           shadow sunshine football baseball princess abc123 trustno1 changeme
           secret hacker kali)

sp_strength_init() {
    (( ${#SP_LOG2[@]} > 0 )) && return 0
    mapfile -t SP_LOG2 < <(awk 'BEGIN{for(i=0;i<=256;i++){ if(i<2) print 0; else printf "%d\n", log(i)/log(2)*1000 }}')
}

sp_analyze() {
    local pw=${1:-} len i o ch lg pen=0 diff srun=1 sdir=0 reps=0 seqs=0
    local has_u=0 has_l=0 has_d=0 has_s=0 has_x=0 pool=0 lc p hits="" uniq=""
    local -a ords=()
    sp_strength_init
    len=${#pw}
    SP_S_TIPS=()
    SP_S_LEN=$len

    for (( i = 0; i < len; i++ )); do
        ch=${pw:i:1}
        printf -v o '%d' "'$ch"
        ords+=("$o")
        [[ $uniq == *"$ch"* ]] || uniq+=$ch
        if   (( o >= 65 && o <= 90 ));  then has_u=1
        elif (( o >= 97 && o <= 122 )); then has_l=1
        elif (( o >= 48 && o <= 57 ));  then has_d=1
        elif (( o >= 32 && o <= 126 )); then has_s=1
        else has_x=1
        fi
    done
    pool=$(( 26*has_u + 26*has_l + 10*has_d + 33*has_s + 64*has_x ))
    (( pool < 2 )) && pool=2
    lg=${SP_LOG2[pool]}

    # repeats and sequences (3+ consecutive code points going up or down)
    for (( i = 1; i < len; i++ )); do
        diff=$(( ords[i] - ords[i-1] ))
        (( diff == 0 )) && { pen=$(( pen + lg )); reps=1; }
        if (( diff == 1 || diff == -1 )); then
            if (( srun == 1 )); then sdir=$diff; srun=2
            elif (( sdir == diff )); then
                srun=$(( srun + 1 ))
                pen=$(( pen + lg )); seqs=1
            else sdir=$diff; srun=2
            fi
        else
            srun=1; sdir=0
        fi
    done

    # common words / keyboard walks
    lc=${pw,,}
    for p in "${SP_COMMON[@]}"; do
        if [[ $lc == *"$p"* ]]; then
            hits+="${hits:+, }$p"
            i=$(( ${#p} * lg - 12000 ))
            (( i > 0 )) && pen=$(( pen + i ))
        fi
    done

    SP_S_BITS_M=$(( len * lg - pen ))
    (( SP_S_BITS_M < 0 )) && SP_S_BITS_M=0
    (( len < 8  && SP_S_BITS_M > 25000 )) && SP_S_BITS_M=25000
    (( len < 12 && SP_S_BITS_M > 59000 )) && SP_S_BITS_M=59000
    SP_S_BITS=$(( SP_S_BITS_M / 1000 ))
    SP_S_POOL=$pool
    SP_S_SCORE=$(( SP_S_BITS * 100 / 128 ))
    (( SP_S_SCORE > 100 )) && SP_S_SCORE=100

    if   (( SP_S_BITS < 40 )); then SP_S_RATING="WEAK"
    elif (( SP_S_BITS < 60 )); then SP_S_RATING="MODERATE"
    elif (( SP_S_BITS < 80 )); then SP_S_RATING="STRONG"
    else SP_S_RATING="VERY STRONG"
    fi

    SP_S_CLASSES=""
    (( has_u )) && SP_S_CLASSES+="U"
    (( has_l )) && SP_S_CLASSES+="L"
    (( has_d )) && SP_S_CLASSES+="D"
    (( has_s )) && SP_S_CLASSES+="S"
    (( has_x )) && SP_S_CLASSES+="X"

    # recommendations
    if   (( len < 12 )); then SP_S_TIPS+=("Use at least 12 characters (16 or more is recommended).")
    elif (( len < 16 )); then SP_S_TIPS+=("Consider 16+ characters for accounts you care about.")
    fi
    (( has_u )) || SP_S_TIPS+=("Add uppercase letters (A-Z).")
    (( has_l )) || SP_S_TIPS+=("Add lowercase letters (a-z).")
    (( has_d )) || SP_S_TIPS+=("Add numbers (0-9).")
    (( has_s )) || SP_S_TIPS+=("Add special characters such as ! @ # \$ % ^ & *.")
    (( reps ))  && SP_S_TIPS+=("Avoid repeated characters (aa, 11, !!).")
    (( seqs ))  && SP_S_TIPS+=("Avoid sequences such as abc, 123 or 987.")
    [[ -n $hits ]] && SP_S_TIPS+=("Avoid common words and keyboard patterns (found: $hits).")
    (( len > 0 && ${#uniq} * 2 < len )) && SP_S_TIPS+=("Too few unique characters; use more variety.")
    (( ${#SP_S_TIPS[@]} == 0 )) && SP_S_TIPS+=("No improvements needed. Store it in a password manager.")
    return 0
}

# sp_crack_time BITS : rough offline-attack estimate (10 billion guesses/second)
sp_crack_time() {
    awk -v b="$1" 'BEGIN{
        s = 2^(b-1) / 1e10
        if      (s < 1)        print "instantly"
        else if (s < 60)       printf "%.0f seconds\n", s
        else if (s < 3600)     printf "%.0f minutes\n", s/60
        else if (s < 86400)    printf "%.0f hours\n", s/3600
        else if (s < 31557600) printf "%.0f days\n", s/86400
        else if (s < 31557600e3) printf "%.0f years\n", s/31557600
        else if (s < 31557600e6) print "thousands of years"
        else if (s < 31557600e9) print "millions of years"
        else                     print "billions of years or more"
    }'
}

sp_rating_color() {
    case $1 in
        "WEAK")        printf '%s' "$C_RED" ;;
        "MODERATE")    printf '%s' "$C_YEL" ;;
        "STRONG")      printf '%s' "$C_CYN" ;;
        "VERY STRONG") printf '%s' "$C_BGRN" ;;
    esac
}

# sp_meter PERCENT : 24-cell coloured bar
sp_meter() {
    local pct=$1 cells=24 fill empty
    fill=$(( pct * cells / 100 ))
    empty=$(( cells - fill ))
    printf '%s%s%s%s%s' "$(sp_rating_color "$SP_S_RATING")" "$(sp_repeat "$SP_BAR_ON" "$fill")" \
        "$C_DIM" "$(sp_repeat "$SP_BAR_OFF" "$empty")" "$C_RST"
}

# sp_strength_report PASSWORD : full analyzer screen
sp_strength_report() {
    local pw=$1 tip cls
    sp_analyze "$pw"
    printf '\n'
    sp_section "STRENGTH ANALYSIS"
    printf '  %-20s %s\n' "Length" "$SP_S_LEN characters"
    printf '  %-20s ' "Character diversity"
    for cls in U:Upper L:Lower D:Digits S:Special; do
        if [[ $SP_S_CLASSES == *"${cls%%:*}"* ]]; then
            printf '%s[x]%s %s  ' "$C_GRN" "$C_RST" "${cls#*:}"
        else
            printf '%s[ ]%s %s  ' "$C_RED" "$C_RST" "${cls#*:}"
        fi
    done
    printf '\n'
    printf '  %-20s %s bits (pool of %s symbols)\n' "Estimated entropy" "$SP_S_BITS" "$SP_S_POOL"
    printf '  %-20s %s\n' "Offline crack time" "$(sp_crack_time "$SP_S_BITS")"
    printf '  %-20s %s  %s%s%s\n' "Strength" "$(sp_meter "$SP_S_SCORE")" \
        "$(sp_rating_color "$SP_S_RATING")$C_BOLD" "$SP_S_RATING" "$C_RST"
    printf '\n  %sRecommendations%s\n' "$C_BCYN" "$C_RST"
    for tip in "${SP_S_TIPS[@]}"; do
        printf '   %s-%s %s\n' "$C_YEL" "$C_RST" "$tip"
    done
    printf '  %sEstimate assumes 10^10 guesses/s against a fast offline hash.%s\n' "$C_DIM" "$C_RST"
}

# Menu [4]
sp_strength_menu() {
    local choice pw i
    while true; do
        sp_screen_header
        sp_section "PASSWORD STRENGTH ANALYZER"
        printf '  %s[1]%s Type / paste a password (hidden input)\n' "$C_BCYN" "$C_RST"
        if (( ${#SP_SESSION[@]} > 0 )); then
            printf '  %s[2]%s Analyze a password generated this session\n' "$C_BCYN" "$C_RST"
        fi
        printf '  %s[0]%s Back\n\n' "$C_BCYN" "$C_RST"
        sp_ask "Choice" "0"
        choice=$SP_ANS
        case $choice in
            1)
                printf '  Password (input hidden): '
                IFS= read -r -s pw || { printf '\n'; sp_quit 0; }
                printf '\n'
                if [[ -z $pw ]]; then sp_err "Empty input."; sp_pause; continue; fi
                if (( ${#pw} > 1024 )); then sp_err "Input too long (max 1024 characters)."; sp_pause; continue; fi
                sp_strength_report "$pw"
                pw=""
                sp_pause ;;
            2)
                if (( ${#SP_SESSION[@]} == 0 )); then sp_err "Nothing generated yet."; sp_pause; continue; fi
                sp_ask_int "Password number (1-${#SP_SESSION[@]}, newest last)" "${#SP_SESSION[@]}" 1 "${#SP_SESSION[@]}"
                i=$SP_ANS
                sp_strength_report "${SP_SESSION[i-1]}"
                sp_pause ;;
            0|"") return 0 ;;
            *) sp_err "Invalid choice."; sp_pause ;;
        esac
    done
}
