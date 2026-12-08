#!/usr/bin/env bash
# =============================================================================
# SHADOWPASS - modules/generator.sh
# Cryptographically secure password generation.
#
# Randomness
#   Random bytes come from `openssl rand` (OpenSSL CSPRNG) when available,
#   otherwise straight from /dev/urandom (kernel CSPRNG). Bash's $RANDOM is
#   NEVER used. Bytes are read in blocks of 4096, turned into 32-bit integers
#   and consumed through rejection sampling, so every character choice is
#   exactly uniform (no modulo bias). Final ordering uses a Fisher-Yates
#   shuffle driven by the same source.
#
# Public API (all results are returned in globals to avoid subshells, which
# would lose the random pool state):
#   sp_valid_int V MIN MAX        -> SP_INT
#   sp_valid_charset S MIN MAX
#   sp_randint N                  -> SP_R in [0, N)
#   sp_build_charset LENGTH       -> SP_CLASSES[], SP_CHARSET   (reads CFG_*)
#   sp_generate LENGTH            -> SP_PW
#   sp_generate_batch COUNT LEN   -> SP_BATCH[], appends to SP_SESSION[]
#   sp_session_wipe
# =============================================================================

SP_UPPER='ABCDEFGHIJKLMNOPQRSTUVWXYZ'
SP_LOWER='abcdefghijklmnopqrstuvwxyz'
SP_DIGITS='0123456789'
SP_SIMILAR='O0Il1|'          # characters removed by "exclude similar"
SP_LEN_MIN=8
SP_LEN_MAX=256
SP_COUNT_MAX=500

SP_ERR=""
SP_POOL=()
SP_POOL_IDX=0
SP_CLASSES=()
SP_CHARSET=""
SP_R=0
SP_PW=""
SP_CLEAN=""
SP_INT=0
SP_BATCH=()
SP_BATCH_START=0
SP_SESSION=()
SP_SESSION_TS=()

# ---------------------------------------------------------------- validation --

# sp_valid_int VALUE MIN MAX : strict decimal integer within range -> SP_INT
sp_valid_int() {
    [[ ${1:-} =~ ^[0-9]{1,9}$ ]] || return 1
    SP_INT=$((10#$1))
    (( SP_INT >= $2 && SP_INT <= $3 ))
}

# sp_valid_charset STRING MIN MAX : printable, non-space ASCII only
sp_valid_charset() {
    local LC_ALL=C
    local s=${1:-}
    (( ${#s} >= $2 && ${#s} <= $3 )) || return 1
    [[ $s =~ ^[[:graph:]]+$ ]]
}

# ------------------------------------------------------------------ entropy ---

# Refill the pool with 1024 fresh 32-bit unsigned integers.
_sp_refill() {
    SP_POOL=()
    SP_POOL_IDX=0
    if [[ ${SHADOWPASS_RNG:-auto} != urandom ]] && command -v openssl >/dev/null 2>&1; then
        mapfile -t SP_POOL < <(openssl rand 4096 2>/dev/null | od -An -v -tu4 -w4 | tr -d ' ')
    fi
    if (( ${#SP_POOL[@]} < 1024 )); then
        mapfile -t SP_POOL < <(head -c 4096 /dev/urandom 2>/dev/null | od -An -v -tu4 -w4 | tr -d ' ')
    fi
    if (( ${#SP_POOL[@]} < 1024 )); then
        SP_POOL=()
        SP_ERR="Unable to read secure random data (openssl and /dev/urandom failed)."
        return 1
    fi
}

# sp_randint N : unbiased random integer in [0, N) -> SP_R
sp_randint() {
    local n=$1 limit v
    (( n >= 1 && n <= 4294967296 )) || { SP_ERR="sp_randint: bad range"; return 1; }
    limit=$(( 4294967296 - (4294967296 % n) ))
    while :; do
        if (( SP_POOL_IDX >= ${#SP_POOL[@]} )); then
            _sp_refill || return 1
        fi
        v=${SP_POOL[SP_POOL_IDX]}
        SP_POOL_IDX=$(( SP_POOL_IDX + 1 ))
        (( v < limit )) && break
    done
    SP_R=$(( v % n ))
}

# ------------------------------------------------------------------ charsets --

# sp_clean_set CHARS EXCLUDE_FLAG : de-duplicate (and optionally drop look-alikes) -> SP_CLEAN
sp_clean_set() {
    local in=$1 excl=${2:-0} out="" ch i
    for (( i = 0; i < ${#in}; i++ )); do
        ch=${in:i:1}
        [[ $out == *"$ch"* ]] && continue
        if [[ $excl == 1 && $SP_SIMILAR == *"$ch"* ]]; then
            continue
        fi
        out+=$ch
    done
    SP_CLEAN=$out
}

# sp_build_charset LENGTH : derive SP_CLASSES / SP_CHARSET from the CFG_* variables
sp_build_charset() {
    local len=${1:-$CFG_LENGTH} all="" cls
    SP_CLASSES=()
    SP_CHARSET=""
    SP_ERR=""

    if (( CFG_CUSTOM_ONLY )); then
        if [[ -z $CFG_CUSTOM_SET ]]; then
            SP_ERR="Custom-only mode is on but no custom characters are defined."
            return 1
        fi
        sp_clean_set "$CFG_CUSTOM_SET" "$CFG_EXCLUDE_SIMILAR"
        [[ -n $SP_CLEAN ]] && SP_CLASSES+=("$SP_CLEAN")
    else
        if (( CFG_UPPER )); then sp_clean_set "$SP_UPPER" "$CFG_EXCLUDE_SIMILAR"; SP_CLASSES+=("$SP_CLEAN"); fi
        if (( CFG_LOWER )); then sp_clean_set "$SP_LOWER" "$CFG_EXCLUDE_SIMILAR"; SP_CLASSES+=("$SP_CLEAN"); fi
        if (( CFG_DIGITS )); then sp_clean_set "$SP_DIGITS" "$CFG_EXCLUDE_SIMILAR"; SP_CLASSES+=("$SP_CLEAN"); fi
        if (( CFG_SYMBOLS )); then
            sp_clean_set "$CFG_SYMBOL_SET" "$CFG_EXCLUDE_SIMILAR"
            [[ -n $SP_CLEAN ]] && SP_CLASSES+=("$SP_CLEAN")
        fi
        if [[ -n $CFG_CUSTOM_SET ]]; then
            sp_clean_set "$CFG_CUSTOM_SET" "$CFG_EXCLUDE_SIMILAR"
            [[ -n $SP_CLEAN ]] && SP_CLASSES+=("$SP_CLEAN")
        fi
    fi

    if (( ${#SP_CLASSES[@]} == 0 )); then
        SP_ERR="No characters selected. Enable at least one character type."
        return 1
    fi
    for cls in "${SP_CLASSES[@]}"; do all+=$cls; done
    sp_clean_set "$all" 0
    SP_CHARSET=$SP_CLEAN

    if (( ${#SP_CHARSET} < 2 )); then
        SP_ERR="The character set needs at least 2 distinct characters."
        return 1
    fi
    if ! sp_valid_int "$len" "$SP_LEN_MIN" "$SP_LEN_MAX"; then
        SP_ERR="Length must be a whole number between $SP_LEN_MIN and $SP_LEN_MAX."
        return 1
    fi
    if (( len < ${#SP_CLASSES[@]} )); then
        SP_ERR="Length is too short to include every selected character type."
        return 1
    fi
    return 0
}

# ---------------------------------------------------------------- generation --

# sp_generate LENGTH : one password -> SP_PW. Needs sp_build_charset first.
# Guarantees at least one character from every selected class.
sp_generate() {
    local len=$1 cls i j tmp
    local -a chars=()
    (( ${#SP_CLASSES[@]} > 0 )) || { SP_ERR="Character set not built."; return 1; }

    for cls in "${SP_CLASSES[@]}"; do
        sp_randint "${#cls}" || return 1
        chars+=("${cls:SP_R:1}")
    done
    while (( ${#chars[@]} < len )); do
        sp_randint "${#SP_CHARSET}" || return 1
        chars+=("${SP_CHARSET:SP_R:1}")
    done
    # Fisher-Yates shuffle so the guaranteed characters are not predictably placed
    for (( i = ${#chars[@]} - 1; i > 0; i-- )); do
        sp_randint $(( i + 1 )) || return 1
        j=$SP_R
        tmp=${chars[i]}; chars[i]=${chars[j]}; chars[j]=$tmp
    done
    local IFS=
    SP_PW="${chars[*]}"
    return 0
}

# sp_generate_batch COUNT LENGTH : fills SP_BATCH and records it in the session
sp_generate_batch() {
    local count=$1 len=$2 i pw ts
    SP_BATCH=()
    if ! sp_valid_int "$count" 1 "$SP_COUNT_MAX"; then
        SP_ERR="Count must be between 1 and $SP_COUNT_MAX."
        return 1
    fi
    sp_build_charset "$len" || return 1
    for (( i = 0; i < count; i++ )); do
        sp_generate "$len" || return 1
        SP_BATCH+=("$SP_PW")
        if (( count > 1 )) && declare -F sp_progress >/dev/null; then
            sp_progress $(( i + 1 )) "$count" "Generating"
        fi
    done
    SP_PW=""
    SP_BATCH_START=${#SP_SESSION[@]}
    printf -v ts '%(%Y-%m-%d %H:%M:%S)T' -1
    for pw in "${SP_BATCH[@]}"; do
        SP_SESSION+=("$pw")
        SP_SESSION_TS+=("$ts")
    done
    return 0
}

# Forget every secret held in memory.
sp_session_wipe() {
    SP_BATCH=(); SP_SESSION=(); SP_SESSION_TS=(); SP_POOL=()
    SP_PW=""; SP_BATCH_START=0; SP_POOL_IDX=0
}
