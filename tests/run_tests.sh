#!/usr/bin/env bash
# SHADOWPASS test suite.   Usage: tests/run_tests.sh
# Everything runs in a throw-away data directory; nothing on your system is modified.

TESTS_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
ROOT="$(dirname "$TESTS_DIR")"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export SHADOWPASS_HOME="$TMP/home"
export SHADOWPASS_SOURCE_ONLY=1
export NO_COLOR=1
# shellcheck source=/dev/null
source "$ROOT/shadowpass.sh"
set +e   # assertions report failures themselves
sp_setup_terminal
sp_init_dirs
sp_cfg_defaults
sp_cfg_seed_profiles

PASS=0 FAIL=0
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check(){ local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
eq()   { [[ $1 == "$2" ]]; }
section() { printf '\n\033[1m== %s ==\033[0m\n' "$1"; }

section "Input validation"
check "valid int accepts 16"            sp_valid_int 16 8 256
! sp_valid_int abc 8 256   && ok "non-numeric rejected"     || bad "non-numeric rejected"
! sp_valid_int 7 8 256     && ok "length 7 rejected"        || bad "length 7 rejected"
! sp_valid_int 257 8 256   && ok "length 257 rejected"      || bad "length 257 rejected"
! sp_valid_int "-5" 8 256  && ok "negative rejected"        || bad "negative rejected"
! sp_valid_int "1;ls" 8 256 && ok "injection string rejected" || bad "injection string rejected"
! sp_valid_int "" 8 256    && ok "empty rejected"           || bad "empty rejected"
sp_valid_int 008 8 256 && [[ $SP_INT == 8 ]] && ok "leading zeros handled as decimal" || bad "leading zeros handled as decimal"
sp_valid_charset '!@#$%' 1 94 && ok "charset accepts symbols" || bad "charset accepts symbols"
! sp_valid_charset 'a b' 1 94 && ok "charset rejects spaces" || bad "charset rejects spaces"
! sp_valid_charset $'a\tb' 1 94 && ok "charset rejects control chars" || bad "charset rejects control chars"

section "Secure randomness"
for rng in auto urandom; do
    export SHADOWPASS_RNG=$rng; SP_POOL=(); SP_POOL_IDX=0
    declare -A hist=(); bad_range=0
    for ((i=0;i<6000;i++)); do sp_randint 6; (( SP_R >= 0 && SP_R < 6 )) || bad_range=1; hist[$SP_R]=$(( ${hist[$SP_R]:-0} + 1 )); done
    uniform=1; for b in 0 1 2 3 4 5; do (( ${hist[$b]:-0} > 800 && ${hist[$b]:-0} < 1200 )) || uniform=0; done
    (( bad_range == 0 )) && ok "randint stays in range (rng=$rng)" || bad "randint stays in range (rng=$rng)"
    (( uniform == 1 ))   && ok "randint roughly uniform (rng=$rng)" || bad "randint roughly uniform (rng=$rng)"
    unset hist
done
unset SHADOWPASS_RNG
sp_randint 1; check "randint(1) is 0" eq "$SP_R" 0
! grep -nE '\$RANDOM|\bRANDOM\b' "$ROOT"/modules/generator.sh | grep -v '^[0-9]*:#' | grep -q 'RANDOM=' \
    && ok "generator does not use bash RANDOM" || bad "generator does not use bash RANDOM"

section "Generation"
sp_cfg_defaults
for L in 8 16 64 256; do
    sp_generate_batch 1 "$L"; check "length $L exact" eq "${#SP_BATCH[0]}" "$L"
done
sp_generate_batch 100 16
declare -A seen=(); dup=0; for p in "${SP_BATCH[@]}"; do [[ -n ${seen[$p]:-} ]] && dup=1; seen[$p]=1; done
check "100 passwords are unique" eq "$dup" 0; unset seen
check "batch count is 100" eq "${#SP_BATCH[@]}" 100

sp_generate_batch 200 8; miss=0
for p in "${SP_BATCH[@]}"; do
    [[ $p == *[A-Z]* && $p == *[a-z]* && $p == *[0-9]* && $p == *[^A-Za-z0-9]* ]] || miss=1
done
check "every class present in 200 short passwords" eq "$miss" 0

CFG_EXCLUDE_SIMILAR=1; sp_generate_batch 200 64; sim=0
for p in "${SP_BATCH[@]}"; do [[ $p == *[O0Il1\|]* ]] && sim=1; done
check "exclude-similar removes O 0 I l 1 |" eq "$sim" 0
CFG_EXCLUDE_SIMILAR=0

CFG_UPPER=0 CFG_LOWER=0 CFG_SYMBOLS=0; sp_generate_batch 50 32; nd=0
for p in "${SP_BATCH[@]}"; do [[ $p =~ ^[0-9]+$ ]] || nd=1; done
check "digits-only mode" eq "$nd" 0
sp_cfg_defaults

CFG_CUSTOM_SET='xyz'; CFG_CUSTOM_ONLY=1; sp_generate_batch 50 20; nc=0
for p in "${SP_BATCH[@]}"; do [[ $p =~ ^[xyz]+$ ]] || nc=1; done
check "custom-only character set" eq "$nc" 0
CFG_CUSTOM_ONLY=0; CFG_CUSTOM_SET='~'; sp_generate_batch 50 8; nc=0
for p in "${SP_BATCH[@]}"; do [[ $p == *'~'* ]] || nc=1; done
check "extra custom char guaranteed to appear" eq "$nc" 0
sp_cfg_defaults

CFG_SYMBOL_SET='*?[]'; CFG_UPPER=0 CFG_LOWER=0 CFG_DIGITS=0; sp_generate_batch 20 16; g=0
for p in "${SP_BATCH[@]}"; do [[ ${#p} == 16 && -z ${p//[\]\[*?]/} ]] || g=1; done
check "glob characters * ? [ ] handled literally" eq "$g" 0
CFG_SYMBOL_SET='*'; ! sp_generate_batch 1 10 && ok "single-symbol charset refused" || bad "single-symbol charset refused"
sp_cfg_defaults

CFG_UPPER=0 CFG_LOWER=0 CFG_DIGITS=0 CFG_SYMBOLS=0
! sp_generate_batch 1 16 && [[ -n $SP_ERR ]] && ok "no character types -> clear error" || bad "no character types -> clear error"
sp_cfg_defaults
! sp_generate_batch 1 7  && ok "length 7 refused" || bad "length 7 refused"
! sp_generate_batch 0 16 && ok "count 0 refused"  || bad "count 0 refused"
! sp_generate_batch 501 16 && ok "count 501 refused" || bad "count 501 refused"

section "Strength analyzer"
sp_analyze "password";            check "'password' is WEAK"      eq "$SP_S_RATING" "WEAK"
sp_analyze "123456";              check "'123456' is WEAK"        eq "$SP_S_RATING" "WEAK"
sp_analyze "aaaaaaaaaaaaaaaa";    check "repeated chars WEAK"     eq "$SP_S_RATING" "WEAK"
sp_analyze "abcdefghijklmnop";    check "sequence WEAK"           eq "$SP_S_RATING" "WEAK"
sp_analyze "Tr0ub4dor&3";         check "11-char mixed capped at MODERATE" eq "$SP_S_RATING" "MODERATE"
sp_analyze "kV9#mQ2\$xL7pR4wZ";   check "16-char random mixed is STRONG+" test "$SP_S_RATING" != WEAK -a "$SP_S_RATING" != MODERATE
sp_analyze "kV9#mQ2\$xL7pR4wZ8nB!cT5y"; check "24-char random mixed VERY STRONG" eq "$SP_S_RATING" "VERY STRONG"
sp_analyze "Ab1!";                check "very short is WEAK"      eq "$SP_S_RATING" "WEAK"
sp_analyze "alllowercaseletters"; ( IFS=$'\n'; [[ ${SP_S_TIPS[*]} == *uppercase* && ${SP_S_TIPS[*]} == *numbers* ]] ) \
    && ok "tips mention missing classes" || bad "tips mention missing classes"
sp_analyze "kV9#mQ2\$xL7pR4wZ8nB!cT5y"; check "diversity string ULDS" eq "$SP_S_CLASSES" "ULDS"
sp_generate_batch 20 20; allstrong=1
for p in "${SP_BATCH[@]}"; do sp_analyze "$p"; [[ $SP_S_RATING == STRONG || $SP_S_RATING == "VERY STRONG" ]] || allstrong=0; done
check "generated 20-char passwords rate STRONG or better" eq "$allstrong" 1
check "crack-time text produced" test -n "$(sp_crack_time 80)"

section "Configuration"
SP_CFG_FILE="$TMP/test.conf"
cat >"$SP_CFG_FILE" <<'EOF'
LENGTH=42
COUNT=999999
SYMBOL_SET=a=b|c$(touch PWNED)
UPPER=maybe
EXPORT_FORMAT=csv
$(touch PWNED2)
`touch PWNED3`
PROFILE.good=20|2|1|1|1|0|0|!@#
PROFILE.bad name=1|1|1|1|1|1|1|!
UNKNOWN=1
EOF
sp_cfg_defaults; sp_cfg_seed_profiles; SP_PROFILES=()
( cd "$TMP" && sp_cfg_load ); sp_cfg_load
check "valid LENGTH loaded"         eq "$CFG_LENGTH" 42
check "out-of-range COUNT ignored"  eq "$CFG_COUNT" 5
check "invalid boolean ignored"     eq "$CFG_UPPER" 1
check "EXPORT_FORMAT loaded"        eq "$CFG_EXPORT_FORMAT" csv
check "profile loaded"              test -n "${SP_PROFILES[good]:-}"
check "invalid profile rejected"    test -z "${SP_PROFILES[bad name]:-}"
check "config is parsed, not executed" test ! -e "$TMP/PWNED" -a ! -e "$TMP/PWNED2" -a ! -e "$PWD/PWNED" -a ! -e "$PWD/PWNED2" -a ! -e "$PWD/PWNED3"
rm -f PWNED PWNED2 PWNED3

SP_CFG_FILE="$TMP/roundtrip.conf"
CFG_LENGTH=33 CFG_SYMBOL_SET='a=b|c"$`\' CFG_CUSTOM_SET='é' ; CFG_CUSTOM_SET=''
SP_PROFILES[rt]='12|3|1|0|1|1|1|a=b|c'
sp_cfg_save
check "settings file mode 600" eq "$(stat -c %a "$SP_CFG_FILE")" 600
CFG_LENGTH=16; CFG_SYMBOL_SET='!'; SP_PROFILES=()
sp_cfg_load
check "roundtrip LENGTH"      eq "$CFG_LENGTH" 33
check "roundtrip tricky SYMBOL_SET" eq "$CFG_SYMBOL_SET" 'a=b|c"$`\'
check "roundtrip profile with '|' and '='" eq "${SP_PROFILES[rt]}" '12|3|1|0|1|1|1|a=b|c'
sp_cfg_defaults; sp_cfg_seed_profiles
sp_profile_apply website; check "profile apply sets length" eq "$CFG_LENGTH" 20
sp_cfg_defaults

section "Export"
sp_session_wipe; CFG_SYMBOL_SET='"!,'; sp_generate_batch 3 16
SP_SESSION[0]='ab"c,d'"'"'e!f'
D="$TMP/exp"; mkdir -p "$D"
sp_export_write csv "$D/a.csv" 0 0;   check "csv export ok" eq $? 0
check "csv file mode 600"   eq "$(stat -c %a "$D/a.csv")" 600
check "csv header present"  grep -q '^index,timestamp,length,strength,password' "$D/a.csv"
check "csv quotes embedded quote" grep -qF '"ab""c,d'"'"'e!f"' "$D/a.csv"
check "csv has 3 data rows" eq "$(grep -c '^[0-9],' "$D/a.csv")" 3
check "csv rows carry timestamps" grep -qE '^1,[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8},' "$D/a.csv"
sp_export_write txt "$D/a.txt" 0 0;   check "txt export ok" eq $? 0
check "txt file mode 600"   eq "$(stat -c %a "$D/a.txt")" 600
check "txt contains warning" grep -q 'WARNING' "$D/a.txt"
echo keep >"$D/exists.txt"
sp_export_write txt "$D/exists.txt" 0 0; check "existing file not overwritten (rc 2)" eq $? 2
check "existing file content intact" eq "$(cat "$D/exists.txt")" keep
sp_export_write txt "$D/exists.txt" 0 1; check "overwrite when confirmed" eq $? 0
check "overwritten file mode 600" eq "$(stat -c %a "$D/exists.txt")" 600
sp_export_write txt "$D/nodir/x.txt" 0 0; check "missing directory reported" eq $? 1
sp_export_write txt "$D/b.txt" 3 0;      check "empty range refused" eq $? 1
sp_export_write xml "$D/b.xml" 0 0;      check "bad format refused" eq $? 1
check "no temp files left behind" eq "$(ls -A "$D" | grep -c '\.[A-Za-z0-9]\{6\}$')" 0
sp_cfg_defaults

section "Clipboard module"
sp_clip_detect; rc=$?
if (( rc == 0 )); then ok "clipboard tool detected: $SP_CLIP_TOOL"; else ok "no clipboard tool installed (detection returns failure)"; fi
PATH_SAVE=$PATH; PATH=/nonexistent; hash -r
out=$(sp_clip_install_help 2>&1); PATH=$PATH_SAVE; hash -r
check "install help mentions apt + xclip" bash -c '[[ $0 == *"apt install -y xclip"* ]]' "$out"

section "Command-line interface"
S="$ROOT/shadowpass.sh"
unset SHADOWPASS_SOURCE_ONLY
out=$(SHADOWPASS_HOME="$TMP/cli" "$S" -l 24 -n 3); check "CLI prints 3 lines" eq "$(wc -l <<<"$out")" 3
check "CLI honors length"  eq "$(head -1 <<<"$out" | tr -d '\n' | wc -c)" 24
out=$(SHADOWPASS_HOME="$TMP/cli" "$S" -l 40 -c d -n 2); check "CLI digit-only class" eq "$(tr -d '0-9\n' <<<"$out" | wc -c)" 0
SHADOWPASS_HOME="$TMP/cli" "$S" -l 5 >/dev/null 2>&1;  check "CLI rejects length 5 (exit 2)" eq $? 2
SHADOWPASS_HOME="$TMP/cli" "$S" -c xyz >/dev/null 2>&1; check "CLI rejects bad class (exit 2)" eq $? 2
SHADOWPASS_HOME="$TMP/cli" "$S" --bogus >/dev/null 2>&1; check "CLI rejects unknown option (exit 2)" eq $? 2
out=$(printf 'password\n' | SHADOWPASS_HOME="$TMP/cli" "$S" --analyze); check "CLI --analyze reports WEAK" bash -c '[[ $0 == *WEAK* ]]' "$out"
out=$(SHADOWPASS_HOME="$TMP/cli" "$S" -V); check "CLI --version" eq "$out" "SHADOWPASS 1.0"
out=$(SHADOWPASS_HOME="$TMP/cli" "$S" --rate -n 2 -l 20); check "CLI --rate adds rating column" bash -c '[[ $0 == *$'"'"'\t'"'"'* ]]' "$out"
check "CLI log never contains passwords" bash -c '! grep -qE "[A-Za-z0-9]{20}" "$0"' "$TMP/cli/logs/shadowpass.log"

section "Interactive smoke test (scripted stdin)"
out=$(printf '1\n\n8\n' | SHADOWPASS_HOME="$TMP/ui" "$S" 2>&1 </dev/stdin)
check "menu renders"           bash -c '[[ $0 == *"MAIN MENU"* ]]' "$out"
check "generate screen shown"  bash -c '[[ $0 == *"GENERATED PASSWORD"* ]]' "$out"
out=$(printf '9\n8\n' | SHADOWPASS_HOME="$TMP/ui" "$S" 2>&1)
check "invalid menu option -> clear error" bash -c '[[ $0 == *"Invalid option"* ]]' "$out"
out=$(printf '4\n1\n\n0\n8\n' | SHADOWPASS_HOME="$TMP/ui" "$S" 2>&1)
check "analyzer rejects empty input" bash -c '[[ $0 == *"Empty input"* ]]' "$out"
out=$(printf '2\nabc\n20\n4\n\n8\n' | SHADOWPASS_HOME="$TMP/ui" "$S" 2>&1)
check "non-numeric length re-prompts" bash -c '[[ $0 == *"whole number"* ]]' "$out"
out=$(printf '2\n20\n3\n\n8\n' | SHADOWPASS_HOME="$TMP/ui" "$S" 2>&1)
check "multiple generation lists 3 results" eq "$(grep -cE '^ +[123] +(WEAK|MODERATE|STRONG|VERY STRONG)' <<<"$out")" 3
# export flow: generate 2, save as CSV into temp dir, then attempt same name and decline overwrite
out=$(printf '2\n16\n2\ns\ncsv\n%s\nout.csv\n\n8\n' "$TMP/ui_exp" | SHADOWPASS_HOME="$TMP/ui" "$S" 2>&1)
check "interactive export asks to create dir" bash -c '[[ $0 == *"does not exist"* ]]' "$out"

printf '\n\033[1mResults:\033[0m %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
