#!/usr/bin/env bash
# ai-sandbox の deny リストが credential 保管場所と永続化経路を覆っていることを固定する
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source_nix="$root/modules/programs/harness/ai-sandbox.nix"

list_body() {
  awk -v target="$1" '
    $0 == "  " target " = [" { inside = 1; next }
    inside && $0 == "  ];" { exit }
    inside { print }
  ' "$source_nix"
}

assert_list_has() {
  local list=$1 path=$2 body
  body=$(list_body "$list")
  if ! grep -Fq "\"\${home}/${path}\"" <<<"$body"; then
    printf '%s\n' "FAIL: ${list} does not deny ${path}" >&2
    exit 1
  fi
}

secrets=(
  .config/gh/hosts.yml
  .config/herdr/plugins/config
  .hermes/.env
  .local/share/artex/artex-secrets
  .local/share/artex/local.env
  .terraform.d/credentials.tfrc.json
  .npmrc
  .local/share/opencode
  .claude.json
  .zsh_history
  .config/nix/nix.conf
  .aws/sso
  .aws/cli
  .aws/credentials
  .aws/login
  .cloudflared
  .config/.wrangler/config
  .local/state/claude-otel/token
  .local/state/browser-auth
  .cache/hikaevi
)
for path in "${secrets[@]}"; do
  assert_list_has secrets "$path"
done

# ~/.aws/config は profile 解決に要るので読ませ、token cache の子 path だけ deny する
# shellcheck disable=SC2016 # Match the literal Nix home interpolation.
if grep -Fq '"${home}/.aws"' <<<"$(list_body secrets)"; then
  printf '%s\n' 'FAIL: secrets denies ~/.aws entirely; aws cannot resolve profiles inside the sandbox' >&2
  exit 1
fi

persistence=(
  .zshrc
  .zshenv
  .zprofile
  .bashrc
  .bash_profile
  .profile
  .config/git/hooks
  .claude/CLAUDE.md
  .codex/AGENTS.md
  .config/opencode/AGENTS.md
  .pi/agent/APPEND_SYSTEM.md
  .claude/settings.json
  .codex/config.toml
  .config/opencode/opencode.json
  .gemini/config/AGENTS.md
  .gemini/antigravity-cli/settings.json
  .config/ai-sandbox
  .config/claude/sandbox.json
  .aws
  .local/bin
  .local/share/claude
  .local/share/aquaproj-aqua
  .nix-profile
  .spicetify
  .local/state/browser-auth
)
for path in "${persistence[@]}"; do
  assert_list_has persistence "$path"
done

# codex は読む必要のある設定を deny すると起動できないため、write 保護の対象から外す
for path in .codex/AGENTS.md .codex/config.toml .config/ai-sandbox; do
  assert_list_has codexReadable "$path"
done

# codex は ~/.aws を組み込み deny するため read で上書きし、token cache は secrets の子 path deny に任せる
# shellcheck disable=SC2016 # Match the literal Nix home interpolation.
for path in .aws .local/bin .local/share/claude .local/share/aquaproj-aqua .nix-profile .spicetify; do
  assert_list_has codexReadOnly "$path"
done
grep -Fq '// lib.genAttrs codexReadOnly (_: "read")' "$source_nix"
grep -Fq '!builtins.elem p codexReadable && !builtins.elem p codexReadOnly' "$source_nix"
grep -Fq '// lib.genAttrs secrets (_: "deny")' "$source_nix"
grep -Fq '// lib.genAttrs codexPersistence (_: "deny")' "$source_nix"

printf '%s\n' 'ok: ai-sandbox denies credential stores and persistence without breaking codex reads'

# ghtkn / ssh agent / aws broker の socket だけを通す。allowAllUnixSockets は docker.sock 等まで開くため使わない
grep -Fq 'ghtkn/agent.sock' "$source_nix"
grep -Fq 'config.dotfiles.aws.readSocket' "$source_nix"
grep -Fq '(builtins.dirOf config.dotfiles.aws.adminSocket)' "$source_nix"
if grep -Fq 'adminSocket' <(sed -n '/unixSockets = \[/,/\];/p' "$source_nix"); then
  printf '%s\n' 'FAIL: the privileged aws broker socket is reachable from the sandbox' >&2
  exit 1
fi
# sandbox 外で無人実行される git config、常駐 agent の script と binary、pi の extension を書かせない
host_executed=(
  .config/git
  .gitconfig
  dotfiles/.git/hooks
  ghq/github.com/HikaruEgashira/ledger/scripts
  ghq/github.com/HikaruEgashira/ledger/app
  ghq/github.com/HikaruEgashira/parsentry/target/release
  ghq/github.com/HikaruEgashira/parsentry/web
  Applications/oMLX.app
  .pi/agent/extensions
  .pi/agent/settings.json
  .pi/agent/models.json
  .pi/agent/npm
  .pi/agent/git
  .pi/agent/bin
)
for path in "${host_executed[@]}"; do
  assert_list_has hostExecuted "$path"
done
grep -Fq '++ hostExecuted;' "$source_nix"
grep -Fq 'allowUnixSockets = unixSockets;' "$source_nix"
# shellcheck disable=SC2016
grep -Fq 'unix_sockets=${unixSocketsToml}' "$source_nix"
if grep -Fq 'allowAllUnixSockets = true' "$source_nix"; then
  printf '%s\n' 'FAIL: allowAllUnixSockets reopens every unix socket' >&2
  exit 1
fi

# sandbox には署名 agent だけを渡し、認証鍵の agent で外部 host に ssh させない
grep -Fq 'sshAuthSock = config.home.sessionVariables.SSH_SIGN_AUTH_SOCK;' "$source_nix"
if grep -Fq 'SSH_AUTH_SOCK;' "$source_nix" || grep -Fq 'ssh-agent.sock' "$source_nix"; then
  printf '%s\n' 'FAIL: ai-sandbox exposes the ssh auth agent socket' >&2
  exit 1
fi

printf '%s\n' 'ok: ai-sandbox exposes only ghtkn, ssh sign agent and aws broker sockets'

# socket と domain の許可リストを読み込む proxy は Codex の既定で無効
grep -Fq '"features.network_proxy=true"' "$source_nix"
grep -Fq '"127.0.0.1"' "$source_nix"
grep -Fq '"github.com"' "$source_nix"
grep -Fq '"api.github.com"' "$source_nix"
grep -Fq '"*.amazonaws.com"' "$source_nix"
# shellcheck disable=SC2016
grep -Fq 'domains=${codexDomainsToml}' "$source_nix"

# sandbox では hosts.yml が denyRead されるため、gh は token を含まない config dir へ逃がす
# shellcheck disable=SC2016
grep -Fq 'GH_CONFIG_DIR="$HOME/.cache/ai-sandbox/gh"' "$root/lib/package-registry.nix"

printf '%s\n' 'ok: codex proxy allows github domains and gh falls back to a tokenless config dir'

# ghtkn の socket 親 dir は許可しつつ、暗号化 token store は sandbox に見せない
# shellcheck disable=SC2016
grep -Fq '"${config.xdg.cacheHome}/ghtkn/agent"' "$source_nix"

# workflows / actions write を持つ ops agent は socket の親 dir ごと deny し、許可 socket に載せない
grep -Fq '(builtins.dirOf config.dotfiles.ghtkn.opsSocket)' "$source_nix"
if grep -Fq 'ghtkn-ops' <(sed -n '/unixSockets = \[/,/\];/p' "$source_nix") || grep -Fq 'opsSocket' <(sed -n '/unixSockets = \[/,/\];/p' "$source_nix"); then
  printf '%s\n' 'FAIL: the ghtkn ops agent socket is reachable from the sandbox' >&2
  exit 1
fi

printf '%s\n' 'ok: ghtkn encrypted token store and ops agent stay out of the sandbox'

# WSL の DPAPI 保管値と解除 helper は、同じ dir ごと両 sandbox の読み書きから外す
grep -Fq 'dpapiSecrets = lib.optionals config.dotfiles.ghtkn.dpapi.enable [' "$source_nix"
grep -Fxq '    config.dotfiles.ghtkn.dpapi.dir' "$source_nix"
grep -Fq 'denyRead = secrets ++ dpapiSecrets;' "$source_nix"
grep -Fq 'denyWrite = secrets ++ dpapiSecrets ++ persistence;' "$source_nix"
grep -Fq '// lib.genAttrs dpapiSecrets (_: "deny")' "$source_nix"
ghtkn_nix="$root/modules/programs/ghtkn.nix"
# shellcheck disable=SC2016
grep -Fq 'home.file."${cfg.dpapi.dir}/ghtkn-unlock"' "$ghtkn_nix"
# shellcheck disable=SC2016
grep -Fq -- '--store ${lib.escapeShellArg "${cfg.dpapi.dir}/passphrase.dpapi"}' "$ghtkn_nix"

printf '%s\n' 'ok: the DPAPI passphrase store and unlock helper stay out of the sandbox'

# export した PAT / text backend を claude sandbox に継承させず、token 取得経路を agent socket に固定する
grep -Fq 'unset GHTKN_GITHUB_TOKEN GHTKN_BACKEND GHTKN_TEXT_BACKEND_DIR' "$source_nix"
printf '%s\n' 'ok: claude sandbox cannot inherit a PAT'

# 署名 socket を指定して起動された shell (sandbox wrapper) では envExtra が SSH_AUTH_SOCK を認証 agent へ戻さない
grep -Fq "[ \"''\${SSH_AUTH_SOCK-}\" = \${lib.escapeShellArg signAgentSocket} ] || export SSH_AUTH_SOCK=" "$root/modules/programs/ssh.nix"
printf '%s\n' 'ok: zsh envExtra keeps the sign agent socket when already selected'
