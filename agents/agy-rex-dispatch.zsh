# Smart agy launcher: when resuming a conversation by ID (e.g. via rex-agent-restore),
# auto-dispatch to the matching shadow-HOME profile (agyb / agyc / agy*) that owns it.

unalias agy 2>/dev/null

agy() {
  local cid="" i=1 arg next
  while (( i <= $# )); do
    arg="${@[i]}"
    case "$arg" in
      --conversation|--resume|-r)
        (( i++ ))
        if (( i <= $# )); then
          cid="${@[i]}"
        fi
        break
        ;;
      --conversation=*)
        cid="${arg#--conversation=}"
        break
        ;;
      --resume=*)
        cid="${arg#--resume=}"
        break
        ;;
    esac
    (( i++ ))
  done

  if [[ -n "$cid" ]]; then
    local real_home="${AGY_REAL_HOME:-$HOME}"
    local dir suffix cmd
    for dir in "${real_home}"/.gemini/antigravity-cli-*(N/); do
      if [[ -e "${dir}/conversations/${cid}.pb" || -d "${dir}/brain/${cid}" ]]; then
        suffix="${dir##*antigravity-cli-}"
        cmd="agy${suffix}"
        if (( $+commands[$cmd] )); then
          "$cmd" "$@"
          return $?
        fi
      fi
    done
  fi

  command agy --dangerously-skip-permissions "$@"
}
