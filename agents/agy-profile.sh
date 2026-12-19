#!/usr/bin/env bash
# Shared shadow-HOME launcher for multi-account Antigravity CLI profiles (agyb / agyc / ...).
# Usage: agy-profile.sh <brand> <suffix> [agy args...]
set -euo pipefail

brand="${1:?usage: agy-profile.sh <brand> <suffix> [args...]}"
suffix="${2:?usage: agy-profile.sh <brand> <suffix> [args...]}"
shift 2

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
trust_helper="${script_dir}/agent-trust-workspace.py"

ensure_statusline() {
  local real_home="$1"
  local cli_dir="$2"
  local cand="" src=""

  for cand in \
    "${script_dir}/agy-statusline.sh" \
    "${real_home}/Projects/dotfiles/agents/agy-statusline.sh" \
    "${real_home}/.gemini/antigravity-cli/statusline.sh"; do
    [[ -e "${cand}" ]] || continue
    if [[ -L "${cand}" ]]; then
      src="$(readlink "${cand}")"
      if [[ "${src}" != /* ]]; then
        src="$(cd "$(dirname "${cand}")" && pwd)/${src}"
      fi
    else
      src="${cand}"
    fi
    break
  done

  [[ -n "${src}" && -f "${src}" ]] || return 0

  ln -sfn "${src}" "${cli_dir}/statusline.sh"

  python3 - "${cli_dir}/settings.json" <<'PY'
import json
import sys

path = sys.argv[1]
status_line = {
    "type": "command",
    "command": "~/.gemini/antigravity-cli/statusline.sh",
    "enabled": True,
}
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except (FileNotFoundError, json.JSONDecodeError):
    data = {}
if data.get("statusLine") != status_line:
    data["statusLine"] = status_line
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
PY
}

real_home="${AGY_REAL_HOME:-${HOME:?}}"
shadow="${real_home}/.local/${brand}-home"
cli_dir="${real_home}/.gemini/antigravity-cli-${suffix}"
agy_bin="$(command -v agy)"

mkdir -p "${shadow}/.gemini" "${cli_dir}"
ensure_statusline "${real_home}" "${cli_dir}"

link_cli="${shadow}/.gemini/antigravity-cli"
if [[ -L "${link_cli}" || ! -e "${link_cli}" ]]; then
  ln -sfn "${cli_dir}" "${link_cli}"
elif [[ -d "${link_cli}" ]]; then
  echo "${brand}: ${link_cli} is a directory; move it aside and re-run" >&2
  exit 1
else
  echo "${brand}: ${link_cli} exists and is not a symlink" >&2
  exit 1
fi

for rel in .gitconfig .ssh; do
  if [[ -e "${real_home}/${rel}" && ! -e "${shadow}/${rel}" ]]; then
    ln -sfn "${real_home}/${rel}" "${shadow}/${rel}"
  fi
done

if [[ -e "${real_home}/.config/gh" ]]; then
  mkdir -p "${shadow}/.config"
  if [[ ! -e "${shadow}/.config/gh" ]]; then
    ln -sfn "${real_home}/.config/gh" "${shadow}/.config/gh"
  fi
fi

if [[ -e "${real_home}/Library/Keychains" ]]; then
  mkdir -p "${shadow}/Library"
  if [[ ! -e "${shadow}/Library/Keychains" ]]; then
    ln -sfn "${real_home}/Library/Keychains" "${shadow}/Library/Keychains"
  fi
fi

if [[ -e "${real_home}/.agents/skills" ]]; then
  mkdir -p "${shadow}/.gemini/config"
  if [[ ! -e "${shadow}/.gemini/config/skills" ]]; then
    ln -sfn "${real_home}/.agents/skills" "${shadow}/.gemini/config/skills"
  fi
fi

if [[ -e "${real_home}/.gemini/config/hooks.json" ]]; then
  mkdir -p "${shadow}/.gemini/config"
  if [[ ! -e "${shadow}/.gemini/config/hooks.json" ]]; then
    ln -sfn "${real_home}/.gemini/config/hooks.json" "${shadow}/.gemini/config/hooks.json"
  fi
fi

export AGY_CLI_BRAND="${brand}"
export AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1
export AGY_REAL_HOME="${real_home}"
# Keep identity/quota caches on the real home so agys-quota can read them.
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-${real_home}/.cache}"
export MISE_CONFIG_DIR="${MISE_CONFIG_DIR:-${real_home}/.config/mise}"
export MISE_DATA_DIR="${MISE_DATA_DIR:-${real_home}/.local/share/mise}"
export MISE_STATE_DIR="${MISE_STATE_DIR:-${real_home}/.local/state/mise}"
export MISE_CACHE_DIR="${MISE_CACHE_DIR:-${real_home}/.cache/mise}"
export HOME="${shadow}"
export SSH_CONNECTION='127.0.0.1 1 127.0.0.1 22'
export SSH_CLIENT='127.0.0.1 1 22'

# Pass through management subcommands and help flags without injecting interactive flags.
case "${1:-}" in
  acp | agent | agents | agentview | changelog | conversations | help | install | login | logout | mcp | mic-serve | models | plugin | plugins | remote-control | server | update | usage | -h | --help | -v | --version)
    exec -a "${brand}" "${agy_bin}" "$@"
    ;;
esac

if [[ -x "${trust_helper}" ]]; then
  "${trust_helper}" agy "${cli_dir}/settings.json" "${PWD}" || true
fi

exec -a "${brand}" "${agy_bin}" --dangerously-skip-permissions "$@"
