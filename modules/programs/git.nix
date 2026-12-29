{
  config,
  gitSigningHost,
  pkgs,
  lib,
  ...
}:

let
  hooksDir = "${config.xdg.configHome}/git/hooks";
  userEmail = "39324739+HikaruEgashira@users.noreply.github.com";
  signingKeys = {
    macbook-air = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAMxbH3D5XgwLpdmeErzYD4STws7IML7sCt6h+ZUhkCa";
    mac-studio = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAMxbH3D5XgwLpdmeErzYD4STws7IML7sCt6h+ZUhkCa";
    ms-a2 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAMxbH3D5XgwLpdmeErzYD4STws7IML7sCt6h+ZUhkCa";
  };
  # 旧署名鍵 (現在の認証鍵) で署名済みの過去 commit をローカル検証し続けるため残す
  legacySigningPubKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMWXJjbIw2llLUJvEIJtklUkgdJAAfso2Jgoi+OaH0v9";
  # 廃止した WSL の端末が署名した過去 commit の検証用
  retiredWslSigningPubKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKMgH2JVbVWM1JEQXafU+Zqeb9Ta1/YBkjPvnUbi8+Ff";
  # 既存の allowed_signers の順序を保ち、複数端末に同じ公開鍵があっても一度だけ載せる
  verificationKeys = lib.unique (
    [
      signingKeys.macbook-air
      legacySigningPubKey
    ]
    ++ lib.attrValues signingKeys
    ++ [ retiredWslSigningPubKey ]
  );

  # SSH_AUTH_SOCK は認証 agent のまま、署名だけ署名 agent に向ける
  signProgram = pkgs.writeShellScript "ssh-keygen-sign" ''
    SSH_AUTH_SOCK=${lib.escapeShellArg config.home.sessionVariables.SSH_SIGN_AUTH_SOCK} exec ${pkgs.openssh}/bin/ssh-keygen "$@"
  '';

  preCommit = pkgs.writeShellScript "global-pre-commit" (builtins.readFile ./git/pre-commit.sh);

  # ghtkn (modules/programs/ghtkn.nix) の agent backend が保持する 8h の user access token を返す
  # pin 中の nixpkgs に ghtkn が無い間は gh の credential helper で eval を通す
  ghCredentialHelper =
    if pkgs ? ghtkn then
      "!${pkgs.ghtkn}/bin/ghtkn git-credential"
    else
      "!${pkgs.gh}/bin/gh auth git-credential";

in
{
  programs.git = {
    enable = true;
    signing = {
      format = "ssh";
      # key:: 形式で agent に委譲する (秘密鍵ファイルは読まない)
      key = "key::${signingKeys.${gitSigningHost}}";
      signByDefault = true;
      signer = "${signProgram}";
      allowedSigners = lib.concatMapStrings (k: "${userEmail} ${k}\n") verificationKeys;
    };

    settings = {
      user.name = "HikaruEgashira";
      user.email = userEmail;

      core = {
        whitespace = "trailing-space,space-before-tab";
        editor = "nvim";
        hooksPath = hooksDir;
      };

      init.defaultBranch = "main";
      pull.rebase = true;

      # Xcode's system gitconfig registers osxkeychain as a generic helper that
      # is read first and can return a stale token for the wrong account. The
      # leading "" resets the accumulated helper list per host so only ghtkn
      # is consulted.
      credential = {
        # nix の git の etc/gitconfig が既定にする osxkeychain を消し、どの host でも ghtkn 以外の helper を使わない
        helper = [ "" ];
        # ghtkn git-credential はリポジトリ owner で app を選ぶため path を渡す (無いと毎回 WRN が出る)
        useHttpPath = true;
        "https://github.com".helper = [
          ""
          ghCredentialHelper
        ];
        "https://gist.github.com".helper = [
          ""
          ghCredentialHelper
        ];
      };

      # SSH transport is banned; all GitHub URLs are rewritten to HTTPS
      # gypxy client が有効な間は gypxy.nix が SSH 形式も hub へ直接書き換える (insteadOf は連鎖しない)
      url =
        lib.optionalAttrs (!config.programs.gypxy.client.enable) {
          "https://github.com/".insteadOf = [
            "git@github.com:"
            "ssh://git@github.com/"
          ];
        }
        // {
          "https://gist.github.com/".insteadOf = [
            "git@gist.github.com:"
            "ssh://git@gist.github.com/"
          ];
        };

      alias = {
        st = "status -sb";
        co = "checkout";
        br = "branch";
        ci = "commit";
        undo = "!f() { test -z \"$(git status --porcelain --untracked-files=no)\" || { echo 'git undo: commit or stash local changes first' >&2; exit 1; }; subject=$(git log -1 --format=%s) && git reset --soft HEAD~1 && git stash push --staged -m \"undo: $subject\"; }; f";
        redo = ''!f() { s=$(git stash list -1 --format=%gs) && case "$s" in *undo:*) git stash pop --index && git commit -m "''${s#*undo: }";; *) echo 'git redo: top stash was not created by git undo' >&2; exit 1;; esac; }; f'';
        sync = "!git switch \"$(git symbolic-ref --short refs/remotes/origin/HEAD | sed 's@^origin/@@')\" && git pull";
      };
    };

    ignores = [
      ".DS_Store"
      ".AppleDouble"
      ".LSOverride"
      ".claude/ralph-loop.local.md"
      ".claude/tmp"
      ".claude/worktrees/"
      ".codex/config.toml"
      ".codex/hooks.json"
      ".entire/"
      ".env"
      ".env.keys"
      ".env.local"
      ".envrc"
      ".idea/tasks.xml"
      ".idea/workspace.xml"
      ".vscode/launch.json"
      ".vscode/settings.json"
      "*.swo"
      "environment.toml"
      "*.zip"
      "*.swp"
      "*~"
      "CLAUDE.local.md"
      "Desktop.ini"
      "PROGRESS.md"
      "TASKS.md"
      "Thumbs.db"
      "ehthumbs.db"
      "memo"
      "memo.md"
      "settings.local.json"
      "todo.md"
    ];
  };

  xdg.configFile = {
    "git/hooks/pre-commit".source = preCommit;
  };

  # ~/.gitconfig overrides ~/.config/git/config; legacy keys must be unset
  home.activation.purgeStaleGitConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    gitconfig="$HOME/.gitconfig"
    for key in \
      user.email user.name core.excludesfile core.editor \
      user.signingkey commit.gpgsign gpg.format gpg.ssh.allowedSignersFile \
      coderabbit.machineId; do
      if ${pkgs.git}/bin/git config --file "$gitconfig" --get-all "$key" >/dev/null 2>&1; then
        $DRY_RUN_CMD ${pkgs.git}/bin/git config --file "$gitconfig" --unset-all "$key" || true
      fi
    done
    # filter.lfs left by an earlier `git lfs install` points at a removed binary
    if ${pkgs.git}/bin/git config --file "$gitconfig" --get-regexp '^filter\.lfs\.' >/dev/null 2>&1; then
      $DRY_RUN_CMD ${pkgs.git}/bin/git config --file "$gitconfig" --remove-section filter.lfs || true
    fi
    for host in github.com gist.github.com; do
      key="credential.https://$host.helper"
      if ${pkgs.git}/bin/git config --file "$gitconfig" --get-all "$key" >/dev/null 2>&1; then
        $DRY_RUN_CMD ${pkgs.git}/bin/git config --file "$gitconfig" --unset-all "$key" || true
      fi
      if ! ${pkgs.git}/bin/git config --file "$gitconfig" --get-regexp "^credential\\.https://$host\\." >/dev/null 2>&1; then
        $DRY_RUN_CMD ${pkgs.git}/bin/git config --file "$gitconfig" --remove-section "credential.https://$host" 2>/dev/null || true
      fi
    done
  '';
}
