#!/usr/bin/env bash
# ms-a2-source: the only place that knows which repository defines this host and how to read it.
#
#   ms-a2-source name            the repository's name
#   ms-a2-source head <branch>   its commit, or nothing when the branch does not exist
#   ms-a2-source fetch <dir>     fetch main into the git repository <dir> (FETCH_HEAD)
#   ms-a2-source check           borrow a new token and read main with it: can this configuration still fetch?
#
# The repository is private and no secret is placed on the host. The TPM key of the runner (/etc/gh-runner) signs
# in to AWS through Roles Anywhere and borrows a one-hour token that reads this one repository
# (gh-intel/landing-zone bootstrap/ms_a2_source.tf). Without `lender` the repository is read as a public one.
set -euo pipefail
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
config=${MS_A2_SOURCE_CONFIG:?}
cache=${MS_A2_SOURCE_CACHE:-/run/ms-a2-source}
identity=${MS_A2_SOURCE_IDENTITY:-/etc/gh-runner}

get() { jq -r "$1 // empty" "$config"; }
repo=$(get .repository)
lent=$(jq -r 'has("lender")' "$config")

borrow() {
  local region credentials reply name value
  local -A lender
  for name in region function roleArn trustAnchorArn profileArn; do
    value=$(get ".lender.$name")
    [[ -n $value ]] || {
      echo "ms-a2-source: lender.$name is not set" >&2; return 1
    }
    lender[$name]=$value
  done
  region=${lender[region]}
  credentials=$(timeout 60 aws_signing_helper credential-process \
    --certificate "$identity/host.crt" --private-key "$identity/host.tpm.key" \
    --trust-anchor-arn "${lender[trustAnchorArn]}" --profile-arn "${lender[profileArn]}" \
    --role-arn "${lender[roleArn]}" --region "$region") || return 1
  # The credentials go to curl on its standard input, never on a command line.
  reply=$(jq -r --arg region "$region" --arg function "${lender[function]}" '
    "url = \"https://lambda.\($region).amazonaws.com/2015-03-31/functions/\($function)/invocations\"",
    "aws-sigv4 = \"aws:amz:\($region):lambda\"",
    "user = \"\(.AccessKeyId):\(.SecretAccessKey)\"",
    "header = \"x-amz-security-token: \(.SessionToken)\"",
    "header = \"content-type: application/json\"",
    "data = \"{}\""' <<<"$credentials" | curl --silent --show-error --max-time 60 --config -) || return 1
  if ! jq -e '(.token | type == "string") and (.expires_at | type == "string")' >/dev/null 2>&1 <<<"$reply"; then
    # A failure carries a message and no token.
    echo "ms-a2-source: no token was lent: $(jq -r '.errorMessage // .Message // .message // "unreadable reply"' 2>/dev/null <<<"$reply")" >&2
    return 1
  fi
  (
    umask 077
    mkdir -p "$cache"
    printf '%s\n' "$reply" >"$cache/token.$$"
    mv "$cache/token.$$" "$cache/token"
  )
}

# The cached token is used until ten minutes before it expires, so AWS is asked about once an hour.
cached() {
  [[ -s $cache/token ]] &&
    jq -e --argjson now "$(date +%s)" '(.expires_at | fromdateiso8601) > $now + 600' "$cache/token" >/dev/null 2>&1
}

git_with_token() {
  local basic
  basic=$(jq -j '"x-access-token:" + .token' "$cache/token" | base64 | tr -d '\n')
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.https://github.com/.extraheader \
    GIT_CONFIG_VALUE_0="Authorization: Basic $basic" timeout 300 git "$@"
}

read_repo() {
  if [[ $lent != true ]]; then
    timeout 300 git "$@"
    return
  fi
  if cached; then
    if git_with_token "$@"; then return 0; fi
    # The token may have been revoked before it expired.
  fi
  borrow && git_with_token "$@"
}

case "${1:-}" in
name) basename "$repo" .git ;;
head) read_repo ls-remote "$repo" "refs/heads/$2" | cut -f1 ;;
fetch) read_repo -C "$2" fetch --quiet --depth=1 "$repo" refs/heads/main ;;
check)
  rm -f "$cache/token"
  [[ -n $(read_repo ls-remote "$repo" refs/heads/main) ]]
  ;;
*)
  echo "usage: ms-a2-source name | head <branch> | fetch <dir> | check" >&2
  exit 2
  ;;
esac
