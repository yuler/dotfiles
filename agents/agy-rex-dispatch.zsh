# Smart agy launcher: when resuming a conversation by ID (e.g. via rex-agent-restore),
# auto-dispatch to the matching shadow-HOME profile (agyb / agyc / agy*) that owns it.

unalias agy 2>/dev/null

agy() {
  case "${1:-}" in
    acp | agent | agents | agentview | changelog | conversations | help | install | login | logout | mcp | mic-serve | models | plugin | plugins | remote-control | server | update | usage | -h | --help | -v | --version)
      command agy "$@"
      return $?
      ;;
  esac

  local cid="" i=1 arg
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

  local real_home="${AGY_REAL_HOME:-$HOME}"

  if [[ -n "$cid" ]]; then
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

  local helper="${DOTFILES_PATH:-${real_home}/Projects/dotfiles}/agents/agent-trust-workspace.py"
  [[ -x "$helper" ]] && "$helper" agy "${real_home}/.gemini/antigravity-cli/settings.json" "${PWD}" || true

  command agy --dangerously-skip-permissions "$@"
}
