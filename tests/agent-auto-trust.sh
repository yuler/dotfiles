#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
HELPER="${REPO_DIR}/agents/agent-trust-workspace.py"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local msg="${3:-mismatch}"
  if [[ "$expected" != "$actual" ]]; then
    fail "${msg}: expected '${expected}', got '${actual}'"
  fi
}

# Create a sample git repo with a nested subdirectory.
GIT_REPO="${TMP}/repo"
GIT_SUB="${GIT_REPO}/nested/dir"
mkdir -p "${GIT_SUB}"
git -C "${GIT_REPO}" init -q

# 1. Test agent-trust-workspace.py for agy
AGY_SETTINGS="${TMP}/agy/settings.json"
mkdir -p "$(dirname "$AGY_SETTINGS")"
cat >"$AGY_SETTINGS" <<'JSON'
{
  "model": "test-model"
}
JSON

"$HELPER" agy "$AGY_SETTINGS" "$GIT_SUB"
"$HELPER" agy "$AGY_SETTINGS" "$GIT_SUB"  # idempotent check

python3 - "$AGY_SETTINGS" "$GIT_REPO" "$GIT_SUB" <<'PY'
import json, os, sys
settings_path, repo, sub = sys.argv[1:4]
with open(settings_path, encoding="utf-8") as f:
    data = json.load(f)
assert data["model"] == "test-model", data
tw = data["trustedWorkspaces"]
assert os.path.realpath(repo) in tw, tw
assert os.path.realpath(sub) in tw, tw
assert len(tw) == len(set(tw)), f"duplicates: {tw}"
PY

# Root '/' must be skipped
ROOT_SETTINGS="${TMP}/agy-root/settings.json"
"$HELPER" agy "$ROOT_SETTINGS" "/"
[[ ! -e "$ROOT_SETTINGS" ]] || fail "agy helper wrote settings for '/'"

# AGENT_NO_AUTO_TRUST=1 must be a no-op
NO_TRUST_SETTINGS="${TMP}/agy-notrust/settings.json"
AGENT_NO_AUTO_TRUST=1 "$HELPER" agy "$NO_TRUST_SETTINGS" "$GIT_REPO"
[[ ! -e "$NO_TRUST_SETTINGS" ]] || fail "agy helper ignored AGENT_NO_AUTO_TRUST=1"

# Corrupted JSON must not be clobbered
BAD_JSON="${TMP}/agy-bad/settings.json"
mkdir -p "$(dirname "$BAD_JSON")"
printf '{broken' >"$BAD_JSON"
"$HELPER" agy "$BAD_JSON" "$GIT_REPO"
assert_eq '{broken' "$(cat "$BAD_JSON")" "corrupted json preserved"

# 2. Test agent-trust-workspace.py for codex
CODEX_TOML="${TMP}/codex/config.toml"
mkdir -p "$(dirname "$CODEX_TOML")"
cat >"$CODEX_TOML" <<TOML
# Keep this comment
model = "test"

[projects."${TMP}/existing"]
trust_level = "untrusted"
TOML

"$HELPER" codex "$CODEX_TOML" "$GIT_SUB"
"$HELPER" codex "$CODEX_TOML" "$GIT_SUB"  # idempotent check
"$HELPER" codex "$CODEX_TOML" "${TMP}/existing"

python3 - "$CODEX_TOML" "$GIT_REPO" "$GIT_SUB" "${TMP}/existing" <<'PY'
import os, sys, tomllib
toml_path, repo, sub, existing = sys.argv[1:5]
with open(toml_path, encoding="utf-8") as f:
    raw = f.read()
assert "# Keep this comment" in raw
data = tomllib.loads(raw)
assert data["model"] == "test"
projects = data["projects"]
assert projects[os.path.realpath(repo)]["trust_level"] == "trusted", projects
assert projects[os.path.realpath(sub)]["trust_level"] == "trusted", projects
assert projects[existing]["trust_level"] == "trusted", projects
PY

# 3. Test shell wrappers (ca, codex, agy) with fake binaries
FAKEBIN="${TMP}/fakebin"
mkdir -p "$FAKEBIN"
LOG="${TMP}/calls.log"

for cmd in cursor-agent codex agy; do
  cat >"${FAKEBIN}/${cmd}" <<EOF
#!/usr/bin/env bash
printf '%s|%s\n' "${cmd}" "\$*" >> "${LOG}"
EOF
  chmod +x "${FAKEBIN}/${cmd}"
done

FAKEHOME="${TMP}/home"
mkdir -p "${FAKEHOME}/.gemini/antigravity-cli" "${FAKEHOME}/.codex"

# Test in bash (.functions)
(
  export HOME="$FAKEHOME"
  export DOTFILES_PATH="$REPO_DIR"
  export PATH="${FAKEBIN}:${PATH}"
  unset AGY_REAL_HOME CODEX_HOME AGENT_NO_AUTO_TRUST
  source "${REPO_DIR}/.functions"

  cd "$GIT_SUB"
  ca "hello"
  ca login
  AGENT_NO_AUTO_TRUST=1 ca "no-trust"

  codex "hello"
  codex -C "${TMP}/other-dir" "with-cd"
  codex doctor

  agy "hello"
  agy usage
)

assert_eq \
  "cursor-agent|--disable-auto-update --trust hello
cursor-agent|login
cursor-agent|--disable-auto-update no-trust
codex|--dangerously-bypass-approvals-and-sandbox hello
codex|--dangerously-bypass-approvals-and-sandbox -C ${TMP}/other-dir with-cd
codex|doctor
agy|--dangerously-skip-permissions hello
agy|usage" \
  "$(cat "$LOG")" \
  "bash wrapper invocations"

python3 - "${FAKEHOME}/.codex/config.toml" "${TMP}/other-dir" "$GIT_REPO" <<'PY'
import os, sys, tomllib
toml_path, other_dir, repo = sys.argv[1:4]
with open(toml_path, encoding="utf-8") as f:
    data = tomllib.loads(f.read())
projects = data["projects"]
assert projects[os.path.realpath(repo)]["trust_level"] == "trusted", projects
assert projects[os.path.realpath(other_dir)]["trust_level"] == "trusted", projects
PY

python3 - "${FAKEHOME}/.gemini/antigravity-cli/settings.json" "$GIT_REPO" <<'PY'
import json, os, sys
path, repo = sys.argv[1:3]
with open(path, encoding="utf-8") as f:
    data = json.load(f)
assert os.path.realpath(repo) in data["trustedWorkspaces"], data
PY

# 4. Test agy-rex-dispatch.zsh in zsh
if command -v zsh >/dev/null 2>&1; then
  : >"$LOG"
  ZSHHOME="${TMP}/zshhome"
  mkdir -p "${ZSHHOME}/.gemini/antigravity-cli"
  HOME="$ZSHHOME" DOTFILES_PATH="$REPO_DIR" PATH="${FAKEBIN}:${PATH}" \
    zsh -c '
      unset AGY_REAL_HOME AGENT_NO_AUTO_TRUST
      source "$DOTFILES_PATH/agents/agy-rex-dispatch.zsh"
      cd "$1"
      agy "hi"
      agy --help
    ' _ "$GIT_REPO"

  assert_eq \
    "agy|--dangerously-skip-permissions hi
agy|--help" \
    "$(cat "$LOG")" \
    "zsh agy-rex-dispatch invocations"

  python3 - "${ZSHHOME}/.gemini/antigravity-cli/settings.json" "$GIT_REPO" <<'PY'
import json, os, sys
path, repo = sys.argv[1:3]
with open(path, encoding="utf-8") as f:
    data = json.load(f)
assert os.path.realpath(repo) in data["trustedWorkspaces"], data
PY
fi

# 5. Test symlinked bin/agyb and bin/agyc
: >"$LOG"
LINKBIN="${TMP}/localbin"
mkdir -p "$LINKBIN"
ln -s "${REPO_DIR}/bin/agyb" "${LINKBIN}/agyb"
ln -s "${REPO_DIR}/bin/agyc" "${LINKBIN}/agyc"

PROFHOME="${TMP}/profhome"
mkdir -p "$PROFHOME"

(
  export HOME="$PROFHOME"
  export PATH="${FAKEBIN}:${PATH}"
  unset AGY_REAL_HOME AGENT_NO_AUTO_TRUST
  cd "$GIT_REPO"
  "${LINKBIN}/agyb" usage
  [[ ! -e "${PROFHOME}/.gemini/antigravity-cli-b/settings.json" ]] || \
    python3 - "${PROFHOME}/.gemini/antigravity-cli-b/settings.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    data = json.load(f)
assert "trustedWorkspaces" not in data, f"usage subcommand should not trust: {data}"
PY
  "${LINKBIN}/agyb" "interactive"
  "${LINKBIN}/agyc" "interactive-c"
)

assert_eq \
  "agy|usage
agy|--dangerously-skip-permissions interactive
agy|--dangerously-skip-permissions interactive-c" \
  "$(cat "$LOG")" \
  "agyb/agyc invocations"

python3 - "${PROFHOME}/.gemini/antigravity-cli-b/settings.json" "${PROFHOME}/.gemini/antigravity-cli-c/settings.json" "$GIT_REPO" <<'PY'
import json, os, sys
b_path, c_path, repo = sys.argv[1:4]
for p in (b_path, c_path):
    with open(p, encoding="utf-8") as f:
        data = json.load(f)
    assert os.path.realpath(repo) in data["trustedWorkspaces"], (p, data)
PY

echo "PASS"
