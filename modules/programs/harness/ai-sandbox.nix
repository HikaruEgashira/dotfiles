# claude / codex の sandbox 許可と claude の auto mode 規則を 1 箇所で定義し、各 CLI の設定レイヤに配る。
# 方針は「読みは全許可・書きは $HOME とユーザ書き込み可能領域・シークレットだけ deny」。
# live の settings.json / config.toml は触らず、wrapper が --settings / -c で重ねる。
{
  config,
  lib,
  pkgs,
  ...
}:

let
  home = config.home.homeDirectory;
  # gh の実体は store path で固定する。profile のレイアウト (~/.nix-profile か per-user か) は OS / install 方式で変わる
  registry = import ../../../lib/package-registry.nix { inherit pkgs lib; };

  # aqua-proxy は aqua 本体と global config / policy が無いと local registry の package を解決できない
  aquaEnv = lib.concatStringsSep "\n" (
    [ "export PATH=${pkgs.aqua}/bin:$PATH" ]
    ++ lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}") (
      lib.filterAttrs (k: _: lib.hasPrefix "AQUA_" k) config.home.sessionVariables
    )
  );
  aquaBin = "${config.xdg.dataHome}/aquaproj-aqua/bin";

  writable = [
    home
    "/tmp"
    "/private/tmp"
    "/private/var/folders"
    "/usr/local"
  ];

  secrets = [
    "${home}/.ssh"
    "${home}/.gnupg"
    "${home}/.hermes/.env"
    "${home}/.netrc"
    "${home}/.git-credentials"
    "${home}/.kube"
    "${home}/.config/gh/hosts.yml"
    "${home}/.password-store"
    "${home}/.docker/config.json"
    "${home}/.codex/auth.json"
    "${home}/.claude/.credentials.json"
    "${home}/.config/gcloud"
    "${home}/.config/secrets"
    "${home}/.terraform.d/credentials.tfrc.json"
    "${home}/.npmrc"
    "${home}/.local/share/opencode"
    "${home}/.claude.json"
    "${home}/.zsh_history"
    "${home}/.config/nix/nix.conf"
    "${home}/.local/share/ghtkn"
    # socket は許可するが、暗号化 token store は sandbox に読ませない
    "${config.xdg.cacheHome}/ghtkn/agent"
    # ops App (workflows / actions write) の agent。socket・token store・key ごと sandbox から隠す
    (builtins.dirOf config.dotfiles.ghtkn.opsSocket)
    "${config.xdg.dataHome}/ghtkn-ops"
    "${home}/.local/share/artex/local.env"
    "${home}/.local/share/artex/artex-secrets"
    # プラグイン名が可変なため、秘密を含まない設定も含めてディレクトリ全体を拒否する。
    "${home}/.config/herdr/plugins/config"
    # ~/.aws/config は読ませ、SSO token と credential cache だけ broker (aws-cred-agent) の裏に隠す
    "${home}/.aws/sso"
    "${home}/.aws/cli"
    "${home}/.aws/credentials"
    "${home}/.aws/login"
    # Cloudflare: Access の org session / app token と wrangler の OAuth は host 専用。collector の token も同様
    "${home}/.cloudflared"
    "${home}/.config/.wrangler/config"
    "${home}/.local/state/claude-otel/token"
    # 特権 AWS profile の broker。socket の差し替えも接続もさせない
    (builtins.dirOf config.dotfiles.aws.adminSocket)
    # browser-auth の承認監査ログ。要求 id やアカウント名を読ませない
    "${home}/.local/state/browser-auth"
  ];
  # ghtkn の passphrase の DPAPI 保管値と解除 helper (WSL だけ)
  dpapiSecrets = lib.optionals config.dotfiles.ghtkn.dpapi.enable [
    config.dotfiles.ghtkn.dpapi.dir
  ];
  # ~/.cache/hikaevi/*.json は hikaevi[bot] の installation token で、sandbox の gh wrapper が使う前提なので deny しない

  # 署名専用 agent だけを SSH_AUTH_SOCK として見せ、認証鍵の agent には繋がせない
  sshAuthSock = config.home.sessionVariables.SSH_SIGN_AUTH_SOCK;

  # allowAllUnixSockets は docker.sock 等まで開くため、ghtkn / ssh agent / aws broker だけを名前で許可する。
  unixSockets = [
    "${config.xdg.cacheHome}/ghtkn/agent.sock"
    sshAuthSock
    config.dotfiles.aws.readSocket
  ];
  unixSocketsToml = "{${lib.concatMapStringsSep "," (p: ''"${p}"="allow"'') unixSockets}}";

  # network proxy 有効時は domain も明示許可が要る。push と gh api と AWS API の最小集合。
  # git は insteadOf で gypxy hub (loopback) を経由する
  codexDomains = [
    "127.0.0.1"
    "github.com"
    "api.github.com"
    "*.amazonaws.com"
  ];
  codexDomainsToml = "{${lib.concatMapStringsSep "," (d: ''"${d}"="allow"'') codexDomains}}";

  # sandbox からの永続化経路 (自動実行・自己書き換え・プロンプト注入) を塞ぐ
  persistence = [
    "${home}/Library/LaunchAgents"
    "/Library/LaunchAgents"
    "/Library/LaunchDaemons"
    "${home}/.zshrc"
    "${home}/.zshenv"
    "${home}/.zprofile"
    "${home}/.bashrc"
    "${home}/.bash_profile"
    "${home}/.profile"
    "${home}/.config/git/hooks"
    "${home}/.claude/CLAUDE.md"
    "${home}/.codex/AGENTS.md"
    "${home}/.config/opencode/AGENTS.md"
    "${home}/.pi/agent/APPEND_SYSTEM.md"
    "${home}/.claude/settings.json"
    "${home}/.codex/config.toml"
    "${home}/.config/opencode/opencode.json"
    "${home}/.config/ai-sandbox"
    "${home}/.config/claude/sandbox.json"
    "${config.xdg.configHome}/ghtkn-ops"
    # browser-auth の監査ログ (audit.jsonl / approver.log) を改ざんさせない
    "${home}/.local/state/browser-auth"
    # host 側 (aws-cred-agent / 通常 terminal / claude-sandbox wrapper) が sandbox 外で読む・実行するもの。
    # ~/.aws/config の credential_process や置換された binary が host で実行されるのを防ぐ
    "${home}/.aws"
    "${home}/.local/bin"
    "${home}/.local/share/claude"
    # Aqua root / nix profile / spicetify は host の PATH 上で ~/.local/bin より前にあり、
    # codex-sandbox wrapper と launchd agent も aquaBin を sandbox 外で実行する
    "${home}/.local/share/aquaproj-aqua"
    "${home}/.nix-profile"
    "${home}/.spicetify"
  ]
  ++ hostExecuted;

  # sandbox 外で無人実行されるもの。git config は core.fsmonitor 等で任意コードを実行でき、
  # ledger の launchd agent は checkout 上の script をそのまま実行する
  hostExecuted = [
    "${home}/.config/git"
    "${home}/.gitconfig"
    "${home}/dotfiles/.git/hooks"
    "${home}/ghq/github.com/HikaruEgashira/ledger/scripts"
    "${home}/ghq/github.com/HikaruEgashira/ledger/app"
  ];

  # codex は 1 path 1 verdict なので、自分が読む設定は write だけ deny できない
  codexReadable = [
    "${home}/.codex/AGENTS.md"
    "${home}/.codex/config.toml"
    "${home}/.config/ai-sandbox"
  ];
  # codex は deny で read も塞がるため、読み実行が要る persistence は read に落とす
  codexReadOnly = [
    "${home}/.aws"
    "${home}/.local/bin"
    "${home}/.local/share/claude"
    "${home}/.local/share/aquaproj-aqua"
    "${home}/.nix-profile"
    "${home}/.spicetify"
  ]
  ++ hostExecuted;
  codexPersistence = lib.filter (
    p: !builtins.elem p codexReadable && !builtins.elem p codexReadOnly
  ) persistence;

  claudeSettings = {
    autoMode = builtins.fromJSON (builtins.readFile ./claude/auto-mode.json);
    sandbox = {
      enabled = true;
      autoAllowBashIfSandboxed = true;
      allowUnsandboxedCommands = true;
      network = {
        allowedDomains = [ "*" ];
        allowUnixSockets = unixSockets;
        allowLocalBinding = true;
        allowMachLookup = [ "*" ];
      };
      filesystem = {
        allowWrite = writable;
        denyRead = secrets ++ dpapiSecrets;
        denyWrite = secrets ++ dpapiSecrets ++ persistence;
      };
      allowAppleEvents = true;
    };
  };

  # codex permission profile: "/" 読取、writable 書込、secrets deny (deny は同特異度に勝つ)
  # codex は credential dir を path 非依存で組み込み deny するため、~/.aws/config だけ read で上書きし、secrets の子 path deny を優先させる
  codexFilesystem = {
    "/" = "read";
  }
  // lib.genAttrs writable (_: "write")
  // lib.genAttrs codexReadOnly (_: "read")
  // lib.genAttrs secrets (_: "deny")
  // lib.genAttrs dpapiSecrets (_: "deny")
  // lib.genAttrs codexPersistence (_: "deny");
  filesystemToml = "{${
    lib.concatMapStringsSep "," (p: ''"${p}"="${codexFilesystem.${p}}"'') (
      builtins.attrNames codexFilesystem
    )
  }}";

  codexArgs = [
    ''default_permissions="dev"''
    "permissions.dev.filesystem=${filesystemToml}"
    "features.network_proxy=true"
    "permissions.dev.network={enabled=true,unix_sockets=${unixSocketsToml},domains=${codexDomainsToml}}"
    # codex は env を渡さないので、agent socket だけ明示的に通す
    "shell_environment_policy.set.SSH_AUTH_SOCK=${lib.escapeShellArg sshAuthSock}"
    "check_for_update_on_startup=false"
  ];

  # エージェントの gh は hikaevi[bot] の installation token で叩き、個人の 5,000/h を消費しない。
  # 対象 owner は hikaevi の config.hikaevi.json の allowed_owners。-R/--repo を優先し、無ければ cwd の origin から引く。
  # read-only 端末では書き込み可能な token を発行しない。
  # token 発行に失敗したとき・明示 GH_TOKEN があるときは個人認証のまま通す。
  ghWrapper = pkgs.writeShellScript "gh-hikaevi" ''
    set -eu
    real=${lib.escapeShellArg "${registry.ghWithGhtkn}/bin/gh"}
    bun=${lib.escapeShellArg "${pkgs.bun}/bin/bun"}
    hikaevi=${lib.escapeShellArg "${home}/ghq/github.com/HikaruEgashira/hikaevi"}
    gypxy=${lib.escapeShellArg config.programs.gypxy.url}
    owner_of() {
      case "$1" in
        https://*/*/*)
          path=''${1#https://}
          host=''${path%%/*}
          [ "''${host##*@}" = github.com ] || return 0
          path=''${path#*/} ;;
        ssh://git@github.com/*/*) path=''${1#ssh://git@github.com/} ;;
        git@github.com:*/*) path=''${1#git@github.com:} ;;
        "$gypxy"/*/*) path=''${1#"$gypxy"/} ;;
        *) return 0 ;;
      esac
      printf '%s\n' "''${path%%/*}"
    }
    if ${
      lib.boolToString (!config.dotfiles.ghtkn.readonly)
    } && [ -z "''${GH_TOKEN:-}" ] && [ -f "$hikaevi/scripts/local-token.ts" ]; then
      repo=""
      prev=""
      for a in "$@"; do
        case "$prev" in -R|--repo) repo=$a ;; esac
        case "$a" in --repo=*) repo=''${a#--repo=} ;; -R?*) repo=''${a#-R} ;; esac
        prev=$a
      done
      case "$repo" in
        "") owner=$(owner_of "$(git remote get-url origin 2>/dev/null || true)") ;;
        *:*) owner=$(owner_of "$repo") ;;
        github.com/*/*) owner=$(owner_of "https://$repo") ;;
        */*/*) owner="" ;;
        *) owner=''${repo%%/*} ;;
      esac
      case "$owner" in
        HikaruEgashira|plenoai)
          # bun は cwd の bunfig.toml と .env を読むため、作業中の repo ではなく hikaevi の checkout で実行する
          if token=$(cd "$hikaevi" && HIKAEVI_CONFIG=config.hikaevi.json "$bun" --no-install scripts/local-token.ts "$owner" 2>/dev/null) && [ -n "$token" ]; then
            export GH_TOKEN="$token"
          fi ;;
      esac
    fi
    # 個人 token の 5,000/h を担当ごとに配る (gh-intel/hikaevi#1412)。installation token に逃げた呼び出しは数えない。
    # 担当 = Claude Code の session (ledger worker・T3 delegate を含む)。枠を超えた担当も、アカウントの実残量が
    # GH_BUDGET_RESERVE (既定 1000) 以上なら通す。下回るときだけ窓の空きまで待ち、GH_BUDGET_WAIT_MAX 秒 (既定 300) を
    # 超える待ちは exit 75 で返す。残量の読み取り (/rate_limit) は上限を消費しない。読めないときは止めない。
    agent=''${LEDGER_AGENT:-''${CLAUDE_CODE_SESSION_ID:-}}
    budget=${lib.escapeShellArg "${home}/ghq/github.com/HikaruEgashira/ledger/app/src/gh-budget.ts"}
    if [ -z "''${GH_TOKEN:-}" ] && [ -n "$agent" ] && [ -f "$budget" ] && command -v bun >/dev/null 2>&1; then
      if ! wait_s=$(bun "$budget" gate "$agent" 2>/dev/null); then
        left=$("$real" api rate_limit --jq '[.resources.core.remaining, .resources.graphql.remaining] | min' 2>/dev/null || true)
        if ! [ "$left" -lt "''${GH_BUDGET_RESERVE:-1000}" ] 2>/dev/null; then
          :
        elif [ -n "$wait_s" ] && [ "$wait_s" -le "''${GH_BUDGET_WAIT_MAX:-300}" ]; then
          echo "gh: GitHub API の残量が ''${left} で、この担当は 1 時間の枠を超えている。''${wait_s}s 待つ (gh-intel/hikaevi#1412)" >&2
          sleep "$wait_s"
        elif [ -n "$wait_s" ]; then
          echo "gh: GitHub API の残量が ''${left} で、この担当は 1 時間の枠を超えている。あと ''${wait_s}s で空く。gh の呼び出しを search / GraphQL にまとめよ (gh-intel/hikaevi#1412)" >&2
          exit 75
        fi
      fi
    fi
    exec "$real" "$@"
  '';

  claudeWrapper = pkgs.writeShellScript "claude-sandbox" ''
    set -eu
    # Claude は Nix / Aqua の管理外。公式 installer が入れ、公式 updater が manifest の sha256 を検証して自己更新する
    real=${lib.escapeShellArg "${home}/.local/bin/claude"}
    [ -x "$real" ] || { echo "ai-sandbox: $real not found. install: curl -fsSL https://claude.ai/install.sh | bash" >&2; exit 127; }
    ${aquaEnv}
    export SSH_AUTH_SOCK=${lib.escapeShellArg sshAuthSock}
    # export した PAT や text backend を sandbox に継承させず、常に agent socket 経由に固定する
    unset GHTKN_GITHUB_TOKEN GHTKN_BACKEND GHTKN_TEXT_BACKEND_DIR GHTKN_CONFIG GHTKN_AGENT_SOCKET GHTKN_AGENT_TOKEN_DIR GHTKN_AGENT_KEY
    export GHTKN_APP=${lib.escapeShellArg config.home.sessionVariables.GHTKN_APP}
    exec "$real" --settings ${lib.escapeShellArg "${config.xdg.configHome}/claude/sandbox.json"} "$@"
  '';

  codexWrapper = pkgs.writeShellScript "codex-sandbox" ''
    set -eu
    real=${lib.escapeShellArg "${aquaBin}/codex"}
    [ -x "$real" ] || { echo "ai-sandbox: $real not found" >&2; exit 127; }
    ${aquaEnv}
    exec "$real" ${lib.concatMapStringsSep " " (a: "-c ${lib.escapeShellArg a}") codexArgs} "$@"
  '';
in
{
  # zsh の path は順序が意味を持つため、重複除去で wrapper dir を先頭固定する。
  programs.zsh.initContent = lib.mkAfter ''
    typeset -U path PATH
    path=("$HOME/.config/ai-sandbox/bin" $path)
  '';

  home.file = {
    ".config/claude/sandbox.json".text = builtins.toJSON claudeSettings;
    ".config/ai-sandbox/bin/claude".source = claudeWrapper;
    ".config/ai-sandbox/bin/codex".source = codexWrapper;
    ".config/ai-sandbox/bin/gh".source = ghWrapper;
  };
}
