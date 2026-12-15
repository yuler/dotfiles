#!/usr/bin/env bash
# ==============================================================================
# agys-quota.sh — Cross-platform (Linux & macOS / Bash 3.2+) multi-account
# Antigravity CLI (agy / agyb / agyc / ...) quota dashboard.
# ==============================================================================
set -euo pipefail

FETCH_TIMEOUT="${AGY_QUOTA_TIMEOUT:-30}"
CACHE_TTL="${AGY_QUOTA_CACHE_TTL:-300}"
MAX_RETRIES="${AGY_QUOTA_RETRIES:-3}"
WATCH_MODE=0
WATCH_INTERVAL=60
JSON_MODE=0
NO_SPIN=0
FRESH_MODE=0

now_ms() {
  jq -n 'now * 1000 | floor' 2>/dev/null || printf '%s000' "$(date +%s)"
}

fmt_ms() {
  awk -v ms="$1" 'BEGIN { printf "%.1fs", ms / 1000 }'
}

# Internal mode used by `gum spin` to run parallel fetches
if [ "${1:-}" = "--_fetch" ]; then
  shift
  fetch_dir="$1"
  shift

  if ! printf '%s' "$MAX_RETRIES" | grep -Eq '^[0-9]+$' || [ "$MAX_RETRIES" -lt 1 ]; then
    MAX_RETRIES=3
  fi

  run_with_timeout() {
    local secs="$1"
    shift
    if command -v timeout >/dev/null 2>&1; then
      timeout "$secs" "$@"
      return $?
    elif command -v gtimeout >/dev/null 2>&1; then
      gtimeout "$secs" "$@"
      return $?
    fi

    # Pure-bash fallback for macOS without GNU coreutils
    "$@" &
    local cmd_pid=$!
    (
      sleep "$secs"
      kill -TERM "$cmd_pid" 2>/dev/null || true
      sleep 1
      kill -KILL "$cmd_pid" 2>/dev/null || true
    ) >/dev/null 2>&1 &
    local watcher_pid=$!
    local rc=0
    wait "$cmd_pid" 2>/dev/null || rc=$?
    kill "$watcher_pid" 2>/dev/null || true
    wait "$watcher_pid" 2>/dev/null || true
    return "$rc"
  }

  pids=""
  for acc in "$@"; do
    (
      out_file="${fetch_dir}/${acc}.json"
      err_file="${fetch_dir}/${acc}.err"
      t0=$(now_ms)
      attempt=1
      final_rc=1
      while [ "$attempt" -le "$MAX_RETRIES" ]; do
        rc=0
        run_with_timeout "$FETCH_TIMEOUT" "$acc" usage --json </dev/null >"$out_file" 2>"$err_file" || rc=$?
        if [ "$rc" -eq 0 ] && [ -s "$out_file" ] && jq -e '((.command.data.groups // []) | length) > 0' "$out_file" >/dev/null 2>&1; then
          final_rc=0
          break
        fi
        final_rc="$rc"
        [ "$final_rc" -eq 0 ] && final_rc=1
        if [ "$attempt" -lt "$MAX_RETRIES" ]; then
          sleep "$attempt"
        fi
        attempt=$((attempt + 1))
      done
      t1=$(now_ms)
      elapsed=$((t1 - t0))
      [ "$elapsed" -lt 0 ] && elapsed=0
      echo "$final_rc" >"${fetch_dir}/${acc}.rc"
      echo "$attempt" >"${fetch_dir}/${acc}.attempts"
      echo "$elapsed" >"${fetch_dir}/${acc}.ms"
    ) &
    pids="${pids} $!"
  done

  for pid in $pids; do
    wait "$pid" 2>/dev/null || true
  done
  exit 0
fi

usage() {
  cat <<'EOF'
Usage: agys-quota [OPTIONS]

Multi-account Antigravity CLI (agy/agyb/agyc/...) quota dashboard.

Options:
  -f, --fresh         Bypass cache and fetch live quota for all accounts.
  -w, --watch [SEC]   Auto-refresh live every SEC seconds (default: 60).
                      Press 'r' to refresh now, 'q' to quit.
      --json          Output aggregated JSON for scripting / bar plugins.
      --no-spin       Disable loading spinner.
  -h, --help          Show this help message.

Environment:
  AGY_ACCOUNTS        Space-separated account commands to query
                      (default: auto-discover `agy` and `agy[a-z]` in PATH).
  AGY_QUOTA_CACHE_TTL Cache TTL in seconds (default: 300; set 0 to disable).
  AGY_QUOTA_RETRIES   Max fetch attempts per account (default: 3).
  AGY_QUOTA_TIMEOUT   Per-account fetch timeout in seconds (default: 30).
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -f|--fresh|--no-cache)
      FRESH_MODE=1
      ;;
    -w|--watch)
      WATCH_MODE=1
      if [ $# -ge 2 ] && printf '%s' "$2" | grep -Eq '^[0-9]+$'; then
        WATCH_INTERVAL="$2"
        shift
      fi
      ;;
    --json)
      JSON_MODE=1
      ;;
    --no-spin)
      NO_SPIN=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'agys-quota: unknown option: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

if [ "$WATCH_INTERVAL" -lt 5 ]; then
  WATCH_INTERVAL=5
fi

# Check required tools
missing=""
if ! command -v jq >/dev/null 2>&1; then
  missing="${missing} jq"
fi
if [ "$JSON_MODE" -eq 0 ] && ! command -v gum >/dev/null 2>&1; then
  missing="${missing} gum"
fi
if [ -n "$missing" ]; then
  printf 'agys-quota: missing required command(s):%s\n' "$missing" >&2
  if [ "$(uname -s)" = "Darwin" ]; then
    printf 'Install on macOS: brew install%s\n' "$missing" >&2
  fi
  exit 1
fi

# ANSI color helpers (Bash 3.2 compatible; synced with agy-statusline.sh)
ESC=$(printf '\033')
RESET="${ESC}[0m"
DIM="${ESC}[2m"
BOLD="${ESC}[1m"
GREEN="${ESC}[32m"
YELLOW="${ESC}[33m"
RED="${ESC}[31m"
CYAN="${ESC}[36m"

brand_ansi() {
  local lower
  lower=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$lower" in
    agy)  printf '%s' "${ESC}[1;36m" ;;  # Bold Cyan
    agyb) printf '%s' "${ESC}[1;95m" ;;  # Bold Bright Magenta
    agyc) printf '%s' "${ESC}[1;93m" ;;  # Bold Bright Yellow
    agyd) printf '%s' "${ESC}[1;92m" ;;  # Bold Bright Green
    agye) printf '%s' "${ESC}[1;94m" ;;  # Bold Bright Blue
    agyf) printf '%s' "${ESC}[1;91m" ;;  # Bold Bright Red
    *)    printf '%s' "${ESC}[1;36m" ;;
  esac
}

pct_ansi() {
  local pct="$1"
  if [ "$pct" -ge 50 ]; then
    printf '%s' "$GREEN"
  elif [ "$pct" -ge 20 ]; then
    printf '%s' "$YELLOW"
  else
    printf '%s' "$RED"
  fi
}

# Discover `agy` and `agy[a-z]` commands in PATH (+ ~/.local/bin)
discover_accounts() {
  if [ -n "${AGY_ACCOUNTS:-}" ]; then
    for acc in $AGY_ACCOUNTS; do
      printf '%s\n' "$acc"
    done
    return
  fi

  local search_path="${PATH}:${HOME}/.local/bin"
  local found=""
  local old_ifs="$IFS"
  IFS=':'
  set -f
  for dir in $search_path; do
    [ -d "$dir" ] || continue
    if [ -f "${dir}/agy" ] && [ -x "${dir}/agy" ]; then
      found="${found} agy"
    fi
    set +f
    for p in "${dir}"/agy[a-z]; do
      [ -e "$p" ] || continue
      [ -f "$p" ] && [ -x "$p" ] || continue
      local base
      base=$(basename "$p")
      found="${found} ${base}"
    done
    set -f
  done
  set +f
  IFS="$old_ifs"

  # Deduplicate and sort (`agy` first, then `agya`, `agyb`, `agyc`, ...)
  local has_agy=0
  local others=""
  for name in $found; do
    if [ "$name" = "agy" ]; then
      has_agy=1
    else
      others="${others}${name}"$'\n'
    fi
  done

  if [ "$has_agy" -eq 1 ]; then
    printf 'agy\n'
  fi
  if [ -n "$others" ]; then
    printf '%s' "$others" | sort -u
  fi
}

# Read cached identity (written by agy-statusline.sh) or optional config override
lookup_identity() {
  local acc="$1"
  local lower
  lower=$(printf '%s' "$acc" | tr '[:upper:]' '[:lower:]')

  local conf_file="${XDG_CONFIG_HOME:-$HOME/.config}/agys-quota.conf"
  if [ -f "$conf_file" ]; then
    local mapped
    mapped=$(awk -F'=' -v k="$lower" '
      /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
      {
        key=$1; gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
        if (tolower(key) == k) {
          val=$0; sub(/^[^=]*=/, "", val)
          gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
          print val
          exit
        }
      }
    ' "$conf_file")
    if [ -n "$mapped" ]; then
      printf '%s' "$mapped"
      return
    fi
  fi

  local cache_file="${XDG_CACHE_HOME:-$HOME/.cache}/agy-identity-${lower}.json"
  if [ -f "$cache_file" ]; then
    jq -r '.email // empty' "$cache_file" 2>/dev/null || true
  fi
}

cache_file_for() {
  local acc="$1"
  local lower
  lower=$(printf '%s' "$acc" | tr '[:upper:]' '[:lower:]')
  local cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}"
  printf '%s/agys-quota-%s.json' "$cache_dir" "$lower"
}

fmt_age_short() {
  local secs="$1"
  if [ "$secs" -lt 60 ]; then
    printf '%ss' "$secs"
  elif [ "$secs" -lt 3600 ]; then
    printf '%sm' $((secs / 60))
  else
    printf '%sh%sm' $((secs / 3600)) $(((secs % 3600) / 60))
  fi
}

# Try reading a valid, fresh cached account JSON and refresh countdowns against now
read_fresh_cache() {
  local acc="$1"
  local email="$2"
  local now_ts="$3"
  local cfile
  cfile=$(cache_file_for "$acc")
  [ -f "$cfile" ] || return 1

  local fetched_at ok
  fetched_at=$(jq -r '.fetched_at // 0' "$cfile" 2>/dev/null || echo 0)
  ok=$(jq -r '.ok // false' "$cfile" 2>/dev/null || echo false)
  [ "$ok" = "true" ] || return 1
  printf '%s' "$fetched_at" | grep -Eq '^[0-9]+$' || return 1

  local age=$((now_ts - fetched_at))
  if [ "$age" -lt 0 ]; then
    age=0
  fi
  if [ "$age" -gt "$CACHE_TTL" ]; then
    return 1
  fi

  jq -c --arg email "$email" --argjson age "$age" '
    def parse_iso:
      if . == null or . == "" then null
      else (sub("\\.[0-9]+Z$"; "Z") | sub("\\+00:00$"; "Z") | try fromdateiso8601 catch null)
      end;
    def fmt_secs($s):
      if $s == null or $s <= 0 then ""
      else
        ($s / 86400 | floor) as $d |
        (($s % 86400) / 3600 | floor) as $h |
        (($s % 3600) / 60 | floor) as $m |
        if $d > 0 then (if $h > 0 then "\($d)d\($h)h" else "\($d)d" end)
        elif $h > 0 then (if $m > 0 then "\($h)h\($m)m" else "\($h)h" end)
        else "\($m)m"
        end
      end;
    def refresh_bucket($b):
      if ($b.active // false) then
        (($b.reset_time | parse_iso) as $ts | if $ts == null then null else ([$ts - (now | floor), 0] | max) end) as $rs |
        $b + {reset_secs: $rs, reset_str: fmt_secs($rs)}
      else
        $b
      end;
    . + {
      email: (if $email != "" then $email else (.email // "") end),
      source: "cache",
      cached: true,
      cache_age_secs: $age,
      fetch_ms: 0,
      attempts: 0,
      gemini_5h: refresh_bucket(.gemini_5h),
      gemini_wk: refresh_bucket(.gemini_wk),
      p3_5h: refresh_bucket(.p3_5h),
      p3_wk: refresh_bucket(.p3_wk)
    }
  ' "$cfile" 2>/dev/null
}

write_account_cache() {
  local acc="$1"
  local item_json="$2"
  local cfile
  cfile=$(cache_file_for "$acc")
  local cdir
  cdir=$(dirname "$cfile")
  mkdir -p "$cdir"
  local tmp="${cfile}.tmp.$$"
  printf '%s\n' "$item_json" >"$tmp" && mv -f "$tmp" "$cfile" || rm -f "$tmp"
}

# Parse a single account's usage JSON into a normalized summary JSON via jq
normalize_account_json() {
  local acc="$1"
  local email="$2"
  local json_file="$3"
  local rc_file="$4"
  local now_ts="$5"
  local ms_file="$6"
  local att_file="$7"

  local rc=1 fetch_ms=0 attempts=1
  if [ -f "$rc_file" ]; then
    rc=$(cat "$rc_file" 2>/dev/null || echo 1)
  fi
  if [ -f "$ms_file" ]; then
    fetch_ms=$(cat "$ms_file" 2>/dev/null || echo 0)
  fi
  if [ -f "$att_file" ]; then
    attempts=$(cat "$att_file" 2>/dev/null || echo 1)
  fi

  if [ "$rc" -ne 0 ] || [ ! -s "$json_file" ]; then
    jq -cn --arg acc "$acc" --arg email "$email" --argjson rc "$rc" --argjson now_ts "$now_ts" --argjson fetch_ms "$fetch_ms" --argjson attempts "$attempts" '
      {
        account: $acc,
        email: $email,
        ok: false,
        source: "live",
        cached: false,
        fetched_at: $now_ts,
        cache_age_secs: 0,
        fetch_ms: $fetch_ms,
        attempts: $attempts,
        error: (if $rc == 124 or $rc == 143 then "timeout" else "fetch_failed" end)
      }
    '
    return
  fi

  jq -c --arg acc "$acc" --arg email "$email" --argjson now_ts "$now_ts" --argjson fetch_ms "$fetch_ms" --argjson attempts "$attempts" '
    def parse_iso:
      if . == null or . == "" then null
      else (sub("\\.[0-9]+Z$"; "Z") | sub("\\+00:00$"; "Z") | try fromdateiso8601 catch null)
      end;
    def fmt_secs($s):
      if $s == null or $s <= 0 then ""
      else
        ($s / 86400 | floor) as $d |
        (($s % 86400) / 3600 | floor) as $h |
        (($s % 3600) / 60 | floor) as $m |
        if $d > 0 then (if $h > 0 then "\($d)d\($h)h" else "\($d)d" end)
        elif $h > 0 then (if $m > 0 then "\($h)h\($m)m" else "\($h)h" end)
        else "\($m)m"
        end
      end;
    def bucket_obj($b):
      if $b == null then
        {active: false, disabled: false, pct: null, reset_time: null, reset_secs: null, reset_str: ""}
      elif ($b.disabled // false) then
        if $b.remaining_fraction == 0 then
          (($b.reset_time | parse_iso) as $ts | if $ts == null then null else ([$ts - (now | floor), 0] | max) end) as $rs |
          {active: true, disabled: true, pct: 0, reset_time: ($b.reset_time // null), reset_secs: $rs, reset_str: fmt_secs($rs)}
        else
          {active: false, disabled: true, pct: null, reset_time: ($b.reset_time // null), reset_secs: null, reset_str: ""}
        end
      elif $b.remaining_fraction == null then
        if ($b.reset_time // "") != "" then
          (($b.reset_time | parse_iso) as $ts | if $ts == null then null else ([$ts - (now | floor), 0] | max) end) as $rs |
          {active: true, disabled: false, pct: 0, reset_time: $b.reset_time, reset_secs: $rs, reset_str: fmt_secs($rs)}
        else
          {active: false, disabled: false, pct: null, reset_time: null, reset_secs: null, reset_str: ""}
        end
      else
        (($b.remaining_fraction * 100 | round) | if . < 0 then 0 elif . > 100 then 100 else . end) as $pct |
        (($b.reset_time | parse_iso) as $ts | if $ts == null then null else ([$ts - (now | floor), 0] | max) end) as $rs |
        {active: true, disabled: false, pct: $pct, reset_time: ($b.reset_time // null), reset_secs: $rs, reset_str: fmt_secs($rs)}
      end;
    def group_score($b5; $bw):
      if ($b5.active and $bw.active) then
        {avail: true, eff: ([$b5.pct, $bw.pct] | min), wk: $bw.pct, h5: $b5.pct}
      elif $bw.active then
        {avail: true, eff: $bw.pct, wk: $bw.pct, h5: -1}
      elif $b5.active then
        {avail: true, eff: $b5.pct, wk: -1, h5: $b5.pct}
      else
        {avail: false, eff: -1, wk: -1, h5: -1}
      end;

    ((.command.data.groups // []) | map(.buckets // []) | add // []) as $all |
    (reduce $all[] as $b ({}; if $b.id then .[$b.id] = $b else . end)) as $map |
    (bucket_obj($map["gemini-5h"])) as $g5 |
    (bucket_obj($map["gemini-weekly"])) as $gw |
    (bucket_obj($map["3p-5h"])) as $p5 |
    (bucket_obj($map["3p-weekly"])) as $pw |
    ([ $all[] | select((.disabled // false) | not) | select(.remaining_amount != null and (.remaining_amount | tonumber) > 0) | (.remaining_amount | tonumber) ] | add // 0) as $cr |
    {
      account: $acc,
      email: $email,
      ok: true,
      source: "live",
      cached: false,
      fetched_at: $now_ts,
      cache_age_secs: 0,
      fetch_ms: $fetch_ms,
      attempts: $attempts,
      gemini_5h: $g5,
      gemini_wk: $gw,
      p3_5h: $p5,
      p3_wk: $pw,
      credits: $cr,
      gemini_score: group_score($g5; $gw),
      p3_score: group_score($p5; $pw)
    }
  ' "$json_file" 2>/dev/null || jq -cn --arg acc "$acc" --arg email "$email" --argjson now_ts "$now_ts" --argjson fetch_ms "$fetch_ms" --argjson attempts "$attempts" '
    {account: $acc, email: $email, ok: false, source: "live", cached: false, fetched_at: $now_ts, cache_age_secs: 0, fetch_ms: $fetch_ms, attempts: $attempts, error: "invalid_json"}
  '
}

format_bucket_plain() {
  local active="$1"
  local disabled="$2"
  local pct="$3"
  local rstr="$4"

  if [ "$active" = "true" ]; then
    if [ -n "$rstr" ]; then
      printf '%s%% (%s)' "$pct" "$rstr"
    else
      printf '%s%%' "$pct"
    fi
  elif [ "$disabled" = "true" ]; then
    printf '%s' "—"
  else
    printf '%s' "—"
  fi
}

format_bucket_colored() {
  local active="$1"
  local disabled="$2"
  local pct="$3"
  local rstr="$4"

  if [ "$active" = "true" ]; then
    local c
    c=$(pct_ansi "$pct")
    if [ -n "$rstr" ]; then
      printf '%s%s%%%s %s(%s)%s' "$c" "$pct" "$RESET" "$DIM" "$rstr" "$RESET"
    else
      printf '%s%s%%%s' "$c" "$pct" "$RESET"
    fi
  else
    printf '%s—%s' "$DIM" "$RESET"
  fi
}

pad_cell() {
  local colored="$1"
  local plain_len="$2"
  local target_w="$3"
  local pad=$((target_w - plain_len))
  printf '%s' "$colored"
  if [ "$pad" -gt 0 ]; then
    printf "%${pad}s" ""
  fi
}

get_term_width() {
  local cols="${COLUMNS:-}"
  if ! printf '%s' "$cols" | grep -Eq '^[0-9]+$' || [ "$cols" -le 0 ]; then
    cols=$(tput cols 2>/dev/null || echo 80)
  fi
  if ! printf '%s' "$cols" | grep -Eq '^[0-9]+$' || [ "$cols" -le 0 ]; then
    cols=80
  fi
  printf '%s' "$cols"
}

short_email() {
  local e="$1"
  printf '%s' "${e%%@*}"
}

render_table_tier() {
  local agg_json="$1"
  local email_mode="$2"    # full | short | none
  local sep_mode="$3"      # wide | tight
  local hdr_mode="$4"      # full | short
  local has_credits="$5"

  local h_acc="ACCOUNT" h_email="EMAIL" h_g5="GEMINI 5H" h_gw="GEMINI WK" h_p5="3P 5H" h_pw="3P WK" h_cr="CREDITS"
  if [ "$hdr_mode" = "short" ]; then
    h_acc="ACC"
    h_email="USER"
    h_g5="GEM 5H"
    h_gw="GEM WK"
    h_cr="CR"
  fi

  local sep="  ${DIM}│${RESET}  "
  local sep_w=5
  if [ "$sep_mode" = "tight" ]; then
    sep=" ${DIM}│${RESET} "
    sep_w=3
  fi

  local w_acc="${#h_acc}" w_email="${#h_email}" w_g5="${#h_g5}" w_gw="${#h_gw}" w_p5="${#h_p5}" w_pw="${#h_pw}" w_cr="${#h_cr}"
  local count
  count=$(printf '%s' "$agg_json" | jq 'length')

  local idx=0
  while [ "$idx" -lt "$count" ]; do
    local row
    row=$(printf '%s' "$agg_json" | jq -c ".[$idx]")
    local acc email ok err is_cached
    acc=$(printf '%s' "$row" | jq -r '.account')
    email=$(printf '%s' "$row" | jq -r '.email // ""')
    ok=$(printf '%s' "$row" | jq -r '.ok')
    err=$(printf '%s' "$row" | jq -r '.error // ""')
    is_cached=$(printf '%s' "$row" | jq -r '.cached // false')

    if [ "$email_mode" = "short" ]; then
      email=$(short_email "$email")
    fi

    local acc_u acc_disp
    acc_u=$(printf '%s' "$acc" | tr '[:lower:]' '[:upper:]')
    acc_disp="$acc_u"
    [ "$is_cached" = "true" ] && acc_disp="${acc_u}~"
    [ "${#acc_disp}" -gt "$w_acc" ] && w_acc="${#acc_disp}"
    [ "${#email}" -gt "$w_email" ] && w_email="${#email}"

    if [ "$ok" = "true" ]; then
      local p_g5 p_gw p_p5 p_pw cr
      p_g5=$(format_bucket_plain \
        "$(printf '%s' "$row" | jq -r '.gemini_5h.active')" \
        "$(printf '%s' "$row" | jq -r '.gemini_5h.disabled')" \
        "$(printf '%s' "$row" | jq -r '.gemini_5h.pct // 0')" \
        "$(printf '%s' "$row" | jq -r '.gemini_5h.reset_str // ""')")
      p_gw=$(format_bucket_plain \
        "$(printf '%s' "$row" | jq -r '.gemini_wk.active')" \
        "$(printf '%s' "$row" | jq -r '.gemini_wk.disabled')" \
        "$(printf '%s' "$row" | jq -r '.gemini_wk.pct // 0')" \
        "$(printf '%s' "$row" | jq -r '.gemini_wk.reset_str // ""')")
      p_p5=$(format_bucket_plain \
        "$(printf '%s' "$row" | jq -r '.p3_5h.active')" \
        "$(printf '%s' "$row" | jq -r '.p3_5h.disabled')" \
        "$(printf '%s' "$row" | jq -r '.p3_5h.pct // 0')" \
        "$(printf '%s' "$row" | jq -r '.p3_5h.reset_str // ""')")
      p_pw=$(format_bucket_plain \
        "$(printf '%s' "$row" | jq -r '.p3_wk.active')" \
        "$(printf '%s' "$row" | jq -r '.p3_wk.disabled')" \
        "$(printf '%s' "$row" | jq -r '.p3_wk.pct // 0')" \
        "$(printf '%s' "$row" | jq -r '.p3_wk.reset_str // ""')")
      cr=$(printf '%s' "$row" | jq -r '.credits // 0')

      [ "${#p_g5}" -gt "$w_g5" ] && w_g5="${#p_g5}"
      [ "${#p_gw}" -gt "$w_gw" ] && w_gw="${#p_gw}"
      [ "${#p_p5}" -gt "$w_p5" ] && w_p5="${#p_p5}"
      [ "${#p_pw}" -gt "$w_pw" ] && w_pw="${#p_pw}"
      [ "${#cr}" -gt "$w_cr" ] && w_cr="${#cr}"
    else
      local err_lbl="ERR(${err})"
      [ "${#err_lbl}" -gt "$w_g5" ] && w_g5="${#err_lbl}"
    fi

    idx=$((idx + 1))
  done

  local header=""
  local total_w=0
  header="$(pad_cell "${BOLD}${h_acc}${RESET}" "${#h_acc}" "$w_acc")"
  total_w="$w_acc"
  if [ "$email_mode" != "none" ]; then
    header="${header}${sep}$(pad_cell "${BOLD}${h_email}${RESET}" "${#h_email}" "$w_email")"
    total_w=$((total_w + sep_w + w_email))
  fi
  header="${header}${sep}$(pad_cell "${BOLD}${h_g5}${RESET}" "${#h_g5}" "$w_g5")"
  header="${header}${sep}$(pad_cell "${BOLD}${h_gw}${RESET}" "${#h_gw}" "$w_gw")"
  header="${header}${sep}$(pad_cell "${BOLD}${h_p5}${RESET}" "${#h_p5}" "$w_p5")"
  header="${header}${sep}$(pad_cell "${BOLD}${h_pw}${RESET}" "${#h_pw}" "$w_pw")"
  total_w=$((total_w + 4 * sep_w + w_g5 + w_gw + w_p5 + w_pw))
  if [ "$has_credits" = "true" ]; then
    header="${header}${sep}$(pad_cell "${BOLD}${h_cr}${RESET}" "${#h_cr}" "$w_cr")"
    total_w=$((total_w + sep_w + w_cr))
  fi

  local rule=""
  local r=0
  while [ "$r" -lt "$total_w" ]; do
    rule="${rule}─"
    r=$((r + 1))
  done

  local body="${header}\n${DIM}${rule}${RESET}"

  idx=0
  while [ "$idx" -lt "$count" ]; do
    local row
    row=$(printf '%s' "$agg_json" | jq -c ".[$idx]")
    local acc email ok err is_cached
    acc=$(printf '%s' "$row" | jq -r '.account')
    email=$(printf '%s' "$row" | jq -r '.email // ""')
    ok=$(printf '%s' "$row" | jq -r '.ok')
    err=$(printf '%s' "$row" | jq -r '.error // ""')
    is_cached=$(printf '%s' "$row" | jq -r '.cached // false')

    if [ "$email_mode" = "short" ]; then
      email=$(short_email "$email")
    fi

    local acc_u bcol acc_colored acc_len
    acc_u=$(printf '%s' "$acc" | tr '[:lower:]' '[:upper:]')
    bcol=$(brand_ansi "$acc")
    if [ "$is_cached" = "true" ]; then
      acc_colored="${bcol}${acc_u}${RESET}${DIM}~${RESET}"
      acc_len=$((${#acc_u} + 1))
    else
      acc_colored="${bcol}${acc_u}${RESET}"
      acc_len="${#acc_u}"
    fi

    local line
    line="$(pad_cell "$acc_colored" "$acc_len" "$w_acc")"

    if [ "$email_mode" != "none" ]; then
      if [ -n "$email" ]; then
        line="${line}${sep}$(pad_cell "${DIM}${email}${RESET}" "${#email}" "$w_email")"
      else
        line="${line}${sep}$(pad_cell "${DIM}—${RESET}" 1 "$w_email")"
      fi
    fi

    if [ "$ok" = "true" ]; then
      local g5_a g5_d g5_p g5_r gw_a gw_d gw_p gw_r p5_a p5_d p5_p p5_r pw_a pw_d pw_p pw_r cr
      g5_a=$(printf '%s' "$row" | jq -r '.gemini_5h.active')
      g5_d=$(printf '%s' "$row" | jq -r '.gemini_5h.disabled')
      g5_p=$(printf '%s' "$row" | jq -r '.gemini_5h.pct // 0')
      g5_r=$(printf '%s' "$row" | jq -r '.gemini_5h.reset_str // ""')

      gw_a=$(printf '%s' "$row" | jq -r '.gemini_wk.active')
      gw_d=$(printf '%s' "$row" | jq -r '.gemini_wk.disabled')
      gw_p=$(printf '%s' "$row" | jq -r '.gemini_wk.pct // 0')
      gw_r=$(printf '%s' "$row" | jq -r '.gemini_wk.reset_str // ""')

      p5_a=$(printf '%s' "$row" | jq -r '.p3_5h.active')
      p5_d=$(printf '%s' "$row" | jq -r '.p3_5h.disabled')
      p5_p=$(printf '%s' "$row" | jq -r '.p3_5h.pct // 0')
      p5_r=$(printf '%s' "$row" | jq -r '.p3_5h.reset_str // ""')

      pw_a=$(printf '%s' "$row" | jq -r '.p3_wk.active')
      pw_d=$(printf '%s' "$row" | jq -r '.p3_wk.disabled')
      pw_p=$(printf '%s' "$row" | jq -r '.p3_wk.pct // 0')
      pw_r=$(printf '%s' "$row" | jq -r '.p3_wk.reset_str // ""')

      local p_g5 c_g5 p_gw c_gw p_p5 c_p5 p_pw c_pw
      p_g5=$(format_bucket_plain "$g5_a" "$g5_d" "$g5_p" "$g5_r")
      c_g5=$(format_bucket_colored "$g5_a" "$g5_d" "$g5_p" "$g5_r")
      p_gw=$(format_bucket_plain "$gw_a" "$gw_d" "$gw_p" "$gw_r")
      c_gw=$(format_bucket_colored "$gw_a" "$gw_d" "$gw_p" "$gw_r")
      p_p5=$(format_bucket_plain "$p5_a" "$p5_d" "$p5_p" "$p5_r")
      c_p5=$(format_bucket_colored "$p5_a" "$p5_d" "$p5_p" "$p5_r")
      p_pw=$(format_bucket_plain "$pw_a" "$pw_d" "$pw_p" "$pw_r")
      c_pw=$(format_bucket_colored "$pw_a" "$pw_d" "$pw_p" "$pw_r")

      line="${line}${sep}$(pad_cell "$c_g5" "${#p_g5}" "$w_g5")"
      line="${line}${sep}$(pad_cell "$c_gw" "${#p_gw}" "$w_gw")"
      line="${line}${sep}$(pad_cell "$c_p5" "${#p_p5}" "$w_p5")"
      line="${line}${sep}$(pad_cell "$c_pw" "${#p_pw}" "$w_pw")"

      if [ "$has_credits" = "true" ]; then
        cr=$(printf '%s' "$row" | jq -r '.credits // 0')
        if [ "$cr" != "0" ]; then
          line="${line}${sep}$(pad_cell "${CYAN}${cr}${RESET}" "${#cr}" "$w_cr")"
        else
          line="${line}${sep}$(pad_cell "${DIM}—${RESET}" 1 "$w_cr")"
        fi
      fi
    else
      local err_lbl="ERR(${err})"
      line="${line}${sep}$(pad_cell "${RED}${err_lbl}${RESET}" "${#err_lbl}" "$w_g5")"
      line="${line}${sep}$(pad_cell "${DIM}—${RESET}" 1 "$w_gw")"
      line="${line}${sep}$(pad_cell "${DIM}—${RESET}" 1 "$w_p5")"
      line="${line}${sep}$(pad_cell "${DIM}—${RESET}" 1 "$w_pw")"
      if [ "$has_credits" = "true" ]; then
        line="${line}${sep}$(pad_cell "${DIM}—${RESET}" 1 "$w_cr")"
      fi
    fi

    body="${body}\n${line}"
    idx=$((idx + 1))
  done

  RENDERED_WIDTH="$total_w"
  RENDERED_BODY="$body"
}

render_stacked_body() {
  local agg_json="$1"
  local has_credits="$2"
  local count
  count=$(printf '%s' "$agg_json" | jq 'length')

  local body=""
  local idx=0
  while [ "$idx" -lt "$count" ]; do
    local row
    row=$(printf '%s' "$agg_json" | jq -c ".[$idx]")
    local acc email ok err is_cached
    acc=$(printf '%s' "$row" | jq -r '.account')
    email=$(printf '%s' "$row" | jq -r '.email // ""')
    ok=$(printf '%s' "$row" | jq -r '.ok')
    err=$(printf '%s' "$row" | jq -r '.error // ""')
    is_cached=$(printf '%s' "$row" | jq -r '.cached // false')

    local acc_u bcol
    acc_u=$(printf '%s' "$acc" | tr '[:lower:]' '[:upper:]')
    bcol=$(brand_ansi "$acc")

    local head="${bcol}${acc_u}${RESET}"
    if [ "$is_cached" = "true" ]; then
      head="${head}${DIM}~${RESET}"
    fi
    if [ -n "$email" ]; then
      head="${head} ${DIM}${email}${RESET}"
    fi

    local block="$head"
    if [ "$ok" = "true" ]; then
      local c_g5 c_gw c_p5 c_pw cr
      c_g5=$(format_bucket_colored \
        "$(printf '%s' "$row" | jq -r '.gemini_5h.active')" \
        "$(printf '%s' "$row" | jq -r '.gemini_5h.disabled')" \
        "$(printf '%s' "$row" | jq -r '.gemini_5h.pct // 0')" \
        "$(printf '%s' "$row" | jq -r '.gemini_5h.reset_str // ""')")
      c_gw=$(format_bucket_colored \
        "$(printf '%s' "$row" | jq -r '.gemini_wk.active')" \
        "$(printf '%s' "$row" | jq -r '.gemini_wk.disabled')" \
        "$(printf '%s' "$row" | jq -r '.gemini_wk.pct // 0')" \
        "$(printf '%s' "$row" | jq -r '.gemini_wk.reset_str // ""')")
      c_p5=$(format_bucket_colored \
        "$(printf '%s' "$row" | jq -r '.p3_5h.active')" \
        "$(printf '%s' "$row" | jq -r '.p3_5h.disabled')" \
        "$(printf '%s' "$row" | jq -r '.p3_5h.pct // 0')" \
        "$(printf '%s' "$row" | jq -r '.p3_5h.reset_str // ""')")
      c_pw=$(format_bucket_colored \
        "$(printf '%s' "$row" | jq -r '.p3_wk.active')" \
        "$(printf '%s' "$row" | jq -r '.p3_wk.disabled')" \
        "$(printf '%s' "$row" | jq -r '.p3_wk.pct // 0')" \
        "$(printf '%s' "$row" | jq -r '.p3_wk.reset_str // ""')")

      block="${block}\n  ⚡ Gem  5h: ${c_g5}  Wk: ${c_gw}"
      block="${block}\n  🤖 3P   5h: ${c_p5}  Wk: ${c_pw}"

      if [ "$has_credits" = "true" ]; then
        cr=$(printf '%s' "$row" | jq -r '.credits // 0')
        if [ "$cr" != "0" ]; then
          block="${block}\n  💳 Cr:  ${CYAN}${cr}${RESET}"
        fi
      fi
    else
      block="${block}\n  ${RED}ERR(${err})${RESET}"
    fi

    if [ -n "$body" ]; then
      body="${body}\n\n${block}"
    else
      body="${block}"
    fi
    idx=$((idx + 1))
  done

  RENDERED_BODY="$body"
}

# Build recommendation summary line for a model group (gemini or p3)
format_recommendation() {
  local agg_json="$1"
  local score_key="$2"
  local label="$3"

  local rec_line
  rec_line=$(printf '%s' "$agg_json" | jq -r --arg sk "$score_key" '
    [ .[] | select(.ok == true and .[$sk].avail == true) ] as $ok |
    if ($ok | length) == 0 then
      "NONE"
    else
      ($ok | sort_by([-(.[$sk].eff), -(.[$sk].wk), -(.[$sk].h5), .account]) | .[0]) as $best |
      if $best[$sk].eff <= 0 then
        "EXHAUSTED|" + ($best.account)
      else
        "PICK|" + $best.account + "|" +
        (if $sk == "gemini_score" then
          ([
            (if $best.gemini_5h.active then "5h: \($best.gemini_5h.pct)%" else empty end),
            (if $best.gemini_wk.active then "Wk: \($best.gemini_wk.pct)%" else empty end)
          ] | join(", "))
        else
          ([
            (if $best.p3_5h.active then "5h: \($best.p3_5h.pct)%" else empty end),
            (if $best.p3_wk.active then "Wk: \($best.p3_wk.pct)%" else empty end)
          ] | join(", "))
        end)
      end
    end
  ')

  local kind="${rec_line%%|*}"
  local rest="${rec_line#*|}"
  case "$kind" in
    NONE)
      printf '%s  %s%s无可用数据%s' "$label" "$DIM" "" "$RESET"
      ;;
    EXHAUSTED)
      printf '%s  %s全部耗尽 (0%%)%s' "$label" "$RED" "$RESET"
      ;;
    PICK)
      local acc="${rest%%|*}"
      local detail="${rest#*|}"
      local acc_upper
      acc_upper=$(printf '%s' "$acc" | tr '[:lower:]' '[:upper:]')
      local bcol
      bcol=$(brand_ansi "$acc")
      printf '%s  %s%s%s %s(%s)%s' "$label" "$bcol" "$acc_upper" "$RESET" "$DIM" "$detail" "$RESET"
      ;;
  esac
}

# Collect accounts
ACCOUNTS_LIST=$(discover_accounts)
if [ -z "$ACCOUNTS_LIST" ]; then
  printf 'agys-quota: no agy/agy[a-z] commands found in PATH.\n' >&2
  exit 1
fi

# Temp dir with automatic cleanup
TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/agys-quota.XXXXXX")
cleanup() {
  rm -rf "$TMP_ROOT" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

SCRIPT_PATH="$0"

run_once() {
  local show_spinner="$1"
  local run_t0_ms
  run_t0_ms=$(now_ms)
  local round_dir="${TMP_ROOT}/round"
  rm -rf "$round_dir"
  mkdir -p "$round_dir"

  local now_ts
  now_ts=$(date +%s)
  local use_cache=1
  if [ "$FRESH_MODE" -eq 1 ] || [ "$WATCH_MODE" -eq 1 ] || [ "$CACHE_TTL" -le 0 ]; then
    use_cache=0
  fi

  local need_fetch_csv=""
  local need_fetch_args=""
  for acc in $ACCOUNTS_LIST; do
    local email
    email=$(lookup_identity "$acc")
    if [ "$use_cache" -eq 1 ]; then
      local cached_item
      if cached_item=$(read_fresh_cache "$acc" "$email" "$now_ts"); then
        printf '%s' "$cached_item" >"${round_dir}/${acc}.cached.json"
        continue
      fi
    fi
    if [ -n "$need_fetch_csv" ]; then
      need_fetch_csv="${need_fetch_csv}, ${acc}"
    else
      need_fetch_csv="${acc}"
    fi
    need_fetch_args="${need_fetch_args} ${acc}"
  done

  if [ -n "$need_fetch_args" ]; then
    if [ "$show_spinner" -eq 1 ] && [ "$JSON_MODE" -eq 0 ] && [ "$NO_SPIN" -eq 0 ] && [ -t 1 ]; then
      # shellcheck disable=SC2086
      gum spin --spinner dot --title "Fetching quota (${need_fetch_csv})..." -- \
        bash "$SCRIPT_PATH" --_fetch "$round_dir" $need_fetch_args
    else
      # shellcheck disable=SC2086
      bash "$SCRIPT_PATH" --_fetch "$round_dir" $need_fetch_args
    fi
    now_ts=$(date +%s)
  fi

  # Normalize all accounts into a single JSON array (and update cache for live hits)
  local items=""
  for acc in $ACCOUNTS_LIST; do
    local item
    if [ -f "${round_dir}/${acc}.cached.json" ]; then
      item=$(cat "${round_dir}/${acc}.cached.json")
    else
      local email
      email=$(lookup_identity "$acc")
      item=$(normalize_account_json "$acc" "$email" "${round_dir}/${acc}.json" "${round_dir}/${acc}.rc" "$now_ts" "${round_dir}/${acc}.ms" "${round_dir}/${acc}.attempts")
      if [ "$(printf '%s' "$item" | jq -r '.ok')" = "true" ]; then
        write_account_cache "$acc" "$item"
      fi
    fi
    if [ -n "$items" ]; then
      items="${items},${item}"
    else
      items="${item}"
    fi
  done
  local agg_json="[${items}]"

  if [ "$JSON_MODE" -eq 1 ]; then
    printf '%s\n' "$agg_json" | jq .
    return
  fi

  # Determine optional columns & terminal width
  local has_email has_credits term_w
  has_email=$(printf '%s' "$agg_json" | jq -r 'any(.[]; (.email // "") != "")')
  has_credits=$(printf '%s' "$agg_json" | jq -r 'any(.[]; (.credits // 0) > 0)')
  term_w=$(get_term_width)

  # Responsive layout selection (never clip or wrap table columns)
  RENDERED_WIDTH=0
  RENDERED_BODY=""
  local chosen_box="wide" # wide (pad 0 2) | tight (pad 0 1) | none

  if [ "$has_email" = "true" ]; then
    render_table_tier "$agg_json" "full" "wide" "full" "$has_credits"
    if [ $((RENDERED_WIDTH + 6)) -le "$term_w" ]; then
      chosen_box="wide"
    else
      render_table_tier "$agg_json" "short" "tight" "short" "$has_credits"
      if [ $((RENDERED_WIDTH + 4)) -le "$term_w" ]; then
        chosen_box="tight"
      else
        render_table_tier "$agg_json" "none" "tight" "short" "$has_credits"
        if [ $((RENDERED_WIDTH + 4)) -le "$term_w" ]; then
          chosen_box="tight"
        else
          render_stacked_body "$agg_json" "$has_credits"
          if [ "$term_w" -ge 46 ]; then
            chosen_box="tight"
          else
            chosen_box="none"
          fi
        fi
      fi
    fi
  else
    render_table_tier "$agg_json" "none" "wide" "full" "$has_credits"
    if [ $((RENDERED_WIDTH + 6)) -le "$term_w" ]; then
      chosen_box="wide"
    else
      render_table_tier "$agg_json" "none" "tight" "short" "$has_credits"
      if [ $((RENDERED_WIDTH + 4)) -le "$term_w" ]; then
        chosen_box="tight"
      else
        render_stacked_body "$agg_json" "$has_credits"
        if [ "$term_w" -ge 46 ]; then
          chosen_box="tight"
        else
          chosen_box="none"
        fi
      fi
    fi
  fi

  # Recommendation lines
  local rec_gem rec_3p
  if [ "$term_w" -lt 52 ]; then
    rec_gem=$(format_recommendation "$agg_json" "gemini_score" "⚡ Gem →")
    rec_3p=$(format_recommendation "$agg_json" "p3_score" "🤖 3P  →")
  else
    rec_gem=$(format_recommendation "$agg_json" "gemini_score" "⚡ Gemini     →")
    rec_3p=$(format_recommendation "$agg_json" "p3_score" "🤖 Claude/GPT →")
  fi

  local cached_cnt total_cnt max_age
  cached_cnt=$(printf '%s' "$agg_json" | jq '[.[] | select(.cached == true)] | length')
  total_cnt=$(printf '%s' "$agg_json" | jq 'length')
  max_age=$(printf '%s' "$agg_json" | jq '[.[] | select(.cached == true) | (.cache_age_secs // 0)] | max // 0')

  local run_elapsed_ms=$(( $(now_ms) - run_t0_ms ))
  [ "$run_elapsed_ms" -lt 0 ] && run_elapsed_ms=0
  local elapsed_str
  elapsed_str=$(fmt_ms "$run_elapsed_ms")

  local src_badge=""
  local cache_note=""
  if [ "$cached_cnt" -eq "$total_cnt" ] && [ "$total_cnt" -gt 0 ]; then
    local age_s
    age_s=$(fmt_age_short "$max_age")
    src_badge="${YELLOW}[cache ${age_s} ago · ${elapsed_str}]${RESET}"
    cache_note="${DIM}~ from cache (${age_s} ago) · run with -f for live${RESET}"
  elif [ "$cached_cnt" -gt 0 ]; then
    local live_cnt=$((total_cnt - cached_cnt))
    src_badge="${YELLOW}[mixed: ${cached_cnt} cache, ${live_cnt} live · ${elapsed_str}]${RESET}"
    cache_note="${DIM}~ from cache · run with -f for live${RESET}"
  else
    src_badge="${GREEN}[live · ${elapsed_str}]${RESET}"
  fi

  local now_str
  now_str=$(date '+%H:%M:%S')
  local title_line
  if [ "$term_w" -lt 52 ]; then
    title_line="${BOLD}AGY Quota${RESET} ${DIM}${now_str}${RESET} ${src_badge}"
  else
    title_line="${BOLD}AGY Multi-Account Quota${RESET}  ${DIM}${now_str}${RESET}  ${src_badge}"
  fi
  if [ "$WATCH_MODE" -eq 1 ]; then
    title_line="${title_line}  ${DIM}(${WATCH_INTERVAL}s · r/q)${RESET}"
  fi

  local footer="${rec_gem}\n${rec_3p}"
  if [ -n "$cache_note" ]; then
    footer="${footer}\n${cache_note}"
  fi

  local panel
  if [ "$chosen_box" = "wide" ]; then
    panel=$(printf '%b\n\n%b\n\n%b\n' "$title_line" "$RENDERED_BODY" "$footer" | \
      gum style --border rounded --border-foreground 240 --padding "0 2" --no-strip-ansi)
  elif [ "$chosen_box" = "tight" ]; then
    panel=$(printf '%b\n\n%b\n\n%b\n' "$title_line" "$RENDERED_BODY" "$footer" | \
      gum style --border rounded --border-foreground 240 --padding "0 1" --no-strip-ansi)
  else
    panel=$(printf '%b\n\n%b\n\n%b\n' "$title_line" "$RENDERED_BODY" "$footer")
  fi

  if [ "$WATCH_MODE" -eq 1 ] && [ -t 1 ]; then
    printf '\033[H\033[2J'
  fi
  printf '%s\n' "$panel"
}

if [ "$WATCH_MODE" -eq 0 ]; then
  run_once 1
  exit 0
fi

# Watch mode loop (first run shows spinner; subsequent refreshes redraw without flicker)
first_run=1
while true; do
  run_once "$first_run"
  first_run=0
  key=""
  if read -r -s -n 1 -t "$WATCH_INTERVAL" key 2>/dev/null; then
    case "$key" in
      q|Q)
        break
        ;;
      r|R)
        continue
        ;;
    esac
  fi
done
