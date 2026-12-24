{
  description = "hikae's dotfiles";

  nixConfig = {
    extra-substituters = [
      "https://nix-community.cachix.org"
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # commit で固定し、週次の lock 更新ではなく版を上げる PR で本番の runner を入れ替える
    nix-ephemeral-runner = {
      url = "github:HikaruEgashira/nix-ephemeral-runner/96ffb95ab46d4a276583a14912109aad979e2fd4";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      nix-darwin,
      home-manager,
      disko,
      nixos-wsl,
      treefmt-nix,
      ...
    }:
    let
      overlays = [ ];

      pkgsFor =
        system:
        import nixpkgs {
          inherit system overlays;
          config.allowUnfree = true;
        };

      # ユーザー層は root 権限なしで activate する。linux でも eval して platform mismatch を捕まえる
      mkHome =
        system: gitSigningHost:
        home-manager.lib.homeManagerConfiguration {
          pkgs = pkgsFor system;
          extraSpecialArgs = {
            dotfilesPath = self;
            inherit gitSigningHost;
          };
          modules = [
            ./home.nix
          ];
        };

      mkStudioHome = (mkHome "aarch64-darwin" "mac-studio").extendModules {
        modules = [
          ./modules/programs/omlx
          ./modules/programs/studio-agents
          {
            disabledModules = [ ./modules/programs/claude-otel.nix ];
            dotfiles.browserAuth.bridge.enable = true;
            dotfiles.aws.fleetObserve.enable = true;
          }
        ];
      };

      mkDarwin = system: mkDarwinHost system ./hosts/macbook-air/default.nix;

      mkDarwinHost =
        system: hostModule:
        nix-darwin.lib.darwinSystem {
          specialArgs.dotfilesPath = self;
          modules = [
            hostModule
            {
              nixpkgs = {
                hostPlatform = system;
                inherit overlays;
                config.allowUnfree = true;
              };
              system.configurationRevision = self.rev or self.dirtyRev or null;
            }
          ];
        };

      msA2 = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs; };
        modules = [
          disko.nixosModules.disko
          home-manager.nixosModules.home-manager
          ./hosts/ms-a2/default.nix
          {
            nixpkgs = {
              hostPlatform = "x86_64-linux";
              inherit overlays;
              config.allowUnfree = true;
            };
            system.configurationRevision = self.rev or self.dirtyRev or null;
            home-manager = {
              useGlobalPkgs = true;
              useUserPackages = true;
              extraSpecialArgs = {
                dotfilesPath = self;
                gitSigningHost = "ms-a2";
              };
              users.hikae = {
                imports = [
                  ./home.nix
                  ./hosts/linux/home.nix
                ];
                # 信頼区分が低いので書き込み可能な GitHub token と AWS / Cloudflare の資格情報を置かない
                dotfiles = {
                  ghtkn.readonly = true;
                  aws.enable = false;
                  cloudflare.enable = false;
                };
              };
            };
          }
        ];
      };

      wsl = nixpkgs.lib.nixosSystem {
        modules = [
          nixos-wsl.nixosModules.default
          ./hosts/wsl/default.nix
          {
            nixpkgs = {
              hostPlatform = "x86_64-linux";
              inherit overlays;
              config.allowUnfree = true;
            };
            system.configurationRevision = self.rev or self.dirtyRev or null;
          }
        ];
      };

      msA2Installer = nixpkgs.lib.nixosSystem {
        specialArgs.flakeRef = "github:HikaruEgashira/dotfiles/${self.rev or "main"}";
        modules = [
          ./hosts/ms-a2/installer.nix
          { nixpkgs.hostPlatform = "x86_64-linux"; }
        ];
      };

      xdgConfigFor = system: (mkHome system "macbook-air").config.xdg;

      treefmtFor =
        system:
        treefmt-nix.lib.evalModule nixpkgs.legacyPackages.${system} {
          projectRootFile = "flake.nix";
          programs = {
            nixfmt.enable = true;
            prettier.enable = true;
            shfmt.enable = true;
          };
          settings.formatter.prettier.includes = [
            "*.md"
            "*.yaml"
            "*.yml"
            "*.json"
          ];
          settings.formatter.prettier.excludes = [
            # lazy.nvim rewrites these on every :Lazy sync; formatting them fights the tool
            "modules/programs/nvim/config/*.json"
          ];
        };

      lintAppFor =
        system:
        let
          pkgs = pkgsFor system;
          script = pkgs.writeShellScriptBin "lint" ''
            set -eu
            root="''${PRJ_ROOT:-$(${pkgs.git}/bin/git rev-parse --show-toplevel 2>/dev/null || echo "$PWD")}"
            cd "$root"

            echo "==> statix check (config: statix.toml)"
            ${pkgs.statix}/bin/statix check .

            echo "==> deadnix"
            ${pkgs.deadnix}/bin/deadnix --fail .

            echo "==> shellcheck (tracked *.sh)"
            shfiles=$(${pkgs.git}/bin/git ls-files '*.sh' 2>/dev/null || true)
            if [ -n "$shfiles" ]; then
              # shellcheck disable=SC2086
              ${pkgs.shellcheck}/bin/shellcheck $shfiles
            else
              echo "  (no *.sh tracked)"
            fi

            echo "OK: all linters passed"
          '';
        in
        {
          type = "app";
          program = "${script}/bin/lint";
        };

      auditAppFor =
        system:
        let
          pkgs = pkgsFor system;
          ledger = import ./lib/ledger.nix { lib = pkgs.lib; };
          registry = import ./lib/package-registry.nix {
            inherit pkgs;
            lib = pkgs.lib;
          };
          payload = ledger.toJSON registry.all;
          script = pkgs.writeShellScriptBin "audit" ''
            set -eu
            JSON=${pkgs.lib.escapeShellArg payload}
            echo "## Package Ledger ($(${pkgs.coreutils}/bin/date -u +%FT%TZ))"
            echo ""
            echo "Total entries: $(printf '%s' "$JSON" | ${pkgs.jq}/bin/jq 'length')"
            echo ""
            echo "By purpose:"
            printf '%s' "$JSON" | ${pkgs.jq}/bin/jq -r 'group_by(.purpose) | .[] | "  \(.[0].purpose)\t\(length)"'
            echo ""
            echo "Entries (purpose / source / name / reason):"
            # awk: `column` is util-linux only, not in coreutils
            printf '%s' "$JSON" \
              | ${pkgs.jq}/bin/jq -r 'sort_by(.purpose, .name) | .[] | [.purpose, .source, .name, .reason] | @tsv' \
              | ${pkgs.gawk}/bin/awk -F'\t' '{ printf "  %-8s %-9s %-32s %s\n", $1, $2, $3, $4 }'
            echo ""
            exec ${pkgs.python3}/bin/python3 ${./scripts/gh_extensions.py} \
              "''${XDG_DATA_HOME:-$HOME/.local/share}/gh/extensions"
          '';
        in
        {
          type = "app";
          program = "${script}/bin/audit";
        };
      skillsAuditAppFor =
        system:
        let
          pkgs = pkgsFor system;
          script = pkgs.writeShellScriptBin "skills-audit" ''
            exec ${pkgs.nodejs}/bin/node ${./scripts/skills-audit.mjs} \
              ${pkgs.pi-coding-agent}/lib/node_modules/pi-monorepo/dist/core/skills.js "$@"
          '';
        in
        {
          type = "app";
          program = "${script}/bin/skills-audit";
        };
      launchdKnownLabels =
        let
          inherit (nixpkgs) lib;
          labelsFor =
            home:
            lib.mapAttrsToList (_: a: a.config.Label) (
              lib.filterAttrs (_: a: a.enable) home.config.launchd.agents
            );
        in
        lib.unique (
          lib.concatMap labelsFor [
            self.homeConfigurations.hikae
            self.homeConfigurations."hikae@mac-studio"
          ]
        )
        ++ [
          "com.atlassian.twg.upkeep"
          "com.google.GoogleUpdater.wake"
          "com.ollama.ollama"
          "com.openai.codex-sparkle-progress"
          "com.openai.codex-sparkle-updater"
          "com.openssh.ssh-agent"
          "io.tailscale.ipn.macsys.login-item-helper"
          "jp.kiok.nani.ShipIt"
          "com.anthropic.claudefordesktop.ShipIt"
          "com.t3tools.t3code.ShipIt"
          "now.typeless.desktop.ShipIt"
          "us.zoom.updater"
          "us.zoom.updater.login.check"
          "dev.parsentry.discover"
          "dev.parsentry.web"
          "dev.egahika.ledger.reviewctl-serve"
        ];
      launchdAuditScriptFor =
        system:
        let
          pkgs = pkgsFor system;
          lib = pkgs.lib;
          known = lib.escapeShellArg (lib.concatStringsSep "\n" launchdKnownLabels);
        in
        pkgs.writeShellScriptBin "launchd-audit" ''
          set -eu
          if [ "$(${pkgs.coreutils}/bin/uname -s)" != "Darwin" ]; then
            echo "launchd-audit: macOS only; skipping"
            exit 0
          fi

          echo "## launchd third-party agents ($(${pkgs.coreutils}/bin/date -u +%FT%TZ))"
          echo ""

          known=${known}
          export PATH=${pkgs.bash}/bin:${pkgs.coreutils}/bin:${pkgs.gawk}/bin:${pkgs.gnugrep}/bin
          exec ${pkgs.bash}/bin/bash ${./scripts/launchd-audit.sh} \
            "$known" /bin/launchctl ${./scripts/check-launchd-labels.sh} /usr/bin/plutil
        '';
      launchdAuditAppFor =
        system:
        let
          script = launchdAuditScriptFor system;
        in
        {
          type = "app";
          program = "${script}/bin/launchd-audit";
        };
      xdgAuditAppFor =
        system:
        let
          pkgs = pkgsFor system;
          entries =
            (import ./lib/xdg-entries.nix {
              lib = pkgs.lib;
              inherit (xdgConfigFor system)
                configHome
                cacheHome
                dataHome
                stateHome
                ;
            }).entries;
          manifest = pkgs.writeText "xdg-entries.json" (builtins.toJSON entries);
          script = pkgs.writeShellScriptBin "xdg-audit" ''
            set -eu

            exports=$(${pkgs.coreutils}/bin/env -u __HM_SESS_VARS_SOURCED -u __HM_ZSH_SESS_VARS_SOURCED ${pkgs.zsh}/bin/zsh -lic 'export -p' 2>/dev/null || true)
            drift=""

            report() { printf '  %-9s %-14s %s\n' "$1" "$2" "$3"; }

            echo "## XDG entries ($(${pkgs.coreutils}/bin/date -u +%FT%TZ))"
            echo ""

            while IFS=$'\t' read -r legacy target env override; do
              if [ -e "$HOME/$legacy" ] && [ -e "$target" ]; then
                report DRIFT "~/$legacy" "legacy と target が両方存在 (移設が skip された: $target)"
                drift=1
              elif [ -e "$HOME/$legacy" ]; then
                report PENDING "~/$legacy" "未移設 → activation で $target へ移動する"
              elif [ ! -e "$target" ]; then
                report ABSENT "~/$legacy" "$target は未作成 (対象ツールが未使用なら問題なし)"
              fi

              [ -n "$env" ] || continue
              line=$(${pkgs.gnugrep}/bin/grep -m1 "^export $env=" <<< "$exports" || true)
              if [ -z "$line" ]; then
                report DRIFT "$env" "宣言されているが login shell に export されていない"
                drift=1
                continue
              fi
              value=''${line#"export $env="}
              case "$value" in \'*\') value=''${value#\'}; value=''${value%\'} ;; esac
              if [ "$value" = "$target" ]; then
                report OK "$env" "$value"
              elif [ -n "$override" ]; then
                report OVERRIDE "$env" "$value ($override 所有)"
              else
                report DRIFT "$env" "宣言 $target と live $value が不一致"
                drift=1
              fi
            done < <(${pkgs.jq}/bin/jq -r '.[] | [.legacy, .target, (.env // ""), (.override // "")] | @tsv' ${manifest})

            if [ -n "$drift" ]; then
              echo ""
              echo "drift あり: entries を直すか activation を打ち直す"
              echo "drift=1"
              exit 1
            fi
            echo ""
            echo "OK: XDG entries は宣言どおり"
            echo "drift=0"
          '';
        in
        {
          type = "app";
          program = "${script}/bin/xdg-audit";
        };
      # 各 guard が実際に発火することを強制する (guard を消したら CI が落ちる)
      xdgGuardCheckFor =
        system:
        let
          pkgs = pkgsFor system;
          lib = pkgs.lib;
          inherit (xdgConfigFor system)
            configHome
            cacheHome
            dataHome
            stateHome
            ;
          mkEntry =
            (import ./lib/xdg-entries.nix {
              inherit
                lib
                configHome
                cacheHome
                dataHome
                stateHome
                ;
            }).mkEntry;

          verdict =
            expect: name: entry:
            if (builtins.tryEval (builtins.deepSeq (mkEntry entry) true)).success == expect then
              name
            else
              throw "xdg-entries-guards: '${name}' did not behave as expected";

          cases = [
            (verdict false "absolute legacy" {
              legacy = "/go";
              target = "${dataHome}/go";
              env = "GOPATH";
            })
            (verdict false "parent escape" {
              legacy = "../go";
              target = "${dataHome}/go";
              env = "GOPATH";
            })
            (verdict false "target outside XDG" {
              legacy = "go";
              target = "/etc/evil";
              env = "GOPATH";
            })
            (verdict false "lowercase env" {
              legacy = "go";
              target = "${dataHome}/go";
              env = "gopath";
            })
            (verdict true "valid entry" {
              legacy = "go";
              target = "${dataHome}/go";
              env = "GOPATH";
            })
          ];
        in
        pkgs.runCommand "xdg-entries-guards" { } ''
          cat > $out <<'EOF'
          ${lib.concatStringsSep "\n" cases}
          EOF
        '';
      # MEL: minimum closure that must always build (CI gate)
      melFor =
        system:
        let
          pkgs = pkgsFor system;
        in
        pkgs.linkFarmFromDrvs "hikae-mel-${system}" (
          with pkgs;
          [
            git
            gh
            ripgrep
            fd
            jq
            jj
            zsh
            tmux
            gnupg
            coreutils
          ]
        );
      gateTargets = [
        ".#darwinConfigurations.hikae.system"
        ".#homeConfigurations.hikae.activationPackage"
      ];
      substitutableGateAppFor =
        system:
        let
          pkgs = pkgsFor system;
          script = pkgs.writeShellScriptBin "substitutable-gate" ''
            set -eu
            root="''${PRJ_ROOT:-$(${pkgs.git}/bin/git rev-parse --show-toplevel 2>/dev/null || echo "$HOME/dotfiles")}"
            cd "$root"
            export PATH=${
              pkgs.lib.makeBinPath [
                pkgs.nix
                pkgs.jq
                pkgs.gawk
                pkgs.coreutils
                pkgs.gnugrep
                pkgs.gnused
              ]
            }
            [ "$#" -gt 0 ] || set -- ${pkgs.lib.escapeShellArgs gateTargets}
            export SUBSTITUTABLE_GATE_ALLOWLIST=${./scripts/substitutable-gate-allow.txt}
            exec ${pkgs.bash}/bin/bash ${./scripts/substitutable-gate.sh} "$@"
          '';
        in
        {
          type = "app";
          program = "${script}/bin/substitutable-gate";
        };
      updateAppFor =
        system:
        let
          pkgs = pkgsFor system;
          gate = substitutableGateAppFor system;
          script = pkgs.writeShellScriptBin "update" ''
            set -eu
            root="''${PRJ_ROOT:-$(${pkgs.git}/bin/git rev-parse --show-toplevel 2>/dev/null || echo "$HOME/dotfiles")}"
            cd "$root"

            if [ "$#" -gt 0 ]; then
              echo "unknown argument: $1" >&2
              exit 1
            fi

            echo "==> bumping all inputs to latest"
            ${pkgs.nix}/bin/nix flake update

            echo
            echo "==> changed inputs:"
            ${pkgs.git}/bin/git diff --stat -- flake.lock || true

            echo
            echo "==> substitutable gate"
            ${gate.program}

            echo
            echo "Done — flake.lock updated. Merge it into main through a PR before applying."
          '';
        in
        {
          type = "app";
          program = "${script}/bin/update";
        };
      switchAppFor =
        system:
        let
          pkgs = pkgsFor system;
          darwin-rebuild = nix-darwin.packages.${system}.darwin-rebuild;
          script = pkgs.writeShellScriptBin "switch" ''
            set -eu
            root="''${PRJ_ROOT:-$(${pkgs.git}/bin/git rev-parse --show-toplevel 2>/dev/null || echo "$HOME/dotfiles")}"
            case "$(/usr/sbin/scutil --get LocalHostName 2>/dev/null)" in
              Mac-Studio) host=mac-studio; homeHost=hikae@mac-studio ;;
              *) host=hikae; homeHost=hikae ;;
            esac
            ref=origin/main
            ${pkgs.git}/bin/git -C "$root" rev-parse --verify -q "$ref" >/dev/null || ref=main
            # 検証した commit だけを build し、作業木の未 commit 変更を適用しない
            rev=$(${pkgs.git}/bin/git -C "$root" rev-parse --verify HEAD)
            flake="git+file://$root?rev=$rev"
            PATH="${pkgs.openssh}/bin:${pkgs.git}/bin:$PATH" ${pkgs.python3}/bin/python3 -I ${./scripts/provenance-verify.py} --root "$root" --signers-ref "$ref" --rev "$rev" || {
              echo "switch: provenance verification failed; not applying" >&2
              exit 1
            }
            # ユーザー層を先に activate し、OS 層の sudo 失敗で取り残さない
            home=$(${pkgs.nix}/bin/nix build --no-link --print-out-paths "$flake#homeConfigurations.$homeHost.activationPackage")
            "$home/activate"
            system=$(${pkgs.nix}/bin/nix build --no-link --print-out-paths "$flake#darwinConfigurations.$host.system")
            if [ "$(readlink /run/current-system)" != "$system" ]; then
              # 非対話で sudo できない場合は pending として報告し、ユーザー層の適用結果を保つ
              # TTY の無い agent 向けに SUDO_ASKPASS (sudo -A) か SWITCH_SUDO_STDIN=1 (sudo -S) を受け付ける
              rebuild="${darwin-rebuild}/bin/darwin-rebuild"
              if [ -n "''${SUDO_ASKPASS:-}" ]; then
                /usr/bin/sudo -A "$rebuild" switch --flake "$flake#$host"
              elif [ "''${SWITCH_SUDO_STDIN:-}" = 1 ]; then
                /usr/bin/sudo -S -p "" "$rebuild" switch --flake "$flake#$host"
              elif [ -t 0 ] || /usr/bin/sudo -n true 2>/dev/null; then
                /usr/bin/sudo "$rebuild" switch --flake "$flake#$host"
              else
                echo "switch: OS layer pending (non-interactive sudo unavailable; set SUDO_ASKPASS or SWITCH_SUDO_STDIN=1); user layer applied" >&2
              fi
            fi
          '';
        in
        {
          type = "app";
          program = "${script}/bin/switch";
        };
      telemetryAuditAppFor =
        system:
        let
          pkgs = pkgsFor system;
          script = pkgs.writeShellScriptBin "telemetry-audit" ''
            exec ${pkgs.python3}/bin/python3 -I ${./scripts/telemetry-scan.py} ${./lib/telemetry-ledger.json} "$@" \
              "$HOME/.nix-profile/bin" "$HOME/.local/share/aquaproj-aqua/pkgs" /Applications "$HOME/Applications"
          '';
        in
        {
          type = "app";
          program = "${script}/bin/telemetry-audit";
        };
      telemetryScanCheckFor =
        system:
        let
          pkgs = pkgsFor system;
        in
        pkgs.runCommand "telemetry-scan-test" { } ''
          ${pkgs.bash}/bin/bash ${./tests/telemetry-scan.sh} ${pkgs.python3}/bin/python3 \
            ${./scripts/telemetry-scan.py} ${./lib/telemetry-ledger.json}
          touch "$out"
        '';
      skillsAuditCheckFor =
        system:
        let
          pkgs = pkgsFor system;
        in
        pkgs.runCommand "skills-audit-test" { } ''
          mkdir scripts
          cp ${./scripts/skills-audit.mjs} scripts/skills-audit.mjs
          ${pkgs.nodejs}/bin/node ${./tests/skills-audit.mjs} \
            ${pkgs.pi-coding-agent}/lib/node_modules/pi-monorepo/dist/core/skills.js
          touch "$out"
        '';
      # Studio 用に生成した zsh の起動ファイルを隔離した HOME で読み、転送 socket の扱いを確かめる
      sshForwardedAgentCheckFor =
        system:
        let
          pkgs = pkgsFor system;
          inherit (nixpkgs) lib;
          studio = self.homeConfigurations."hikae@mac-studio".config;
          airSsh = self.homeConfigurations.hikae.config.programs.ssh.settings;
          sudoers = self.darwinConfigurations.mac-studio.config.security.sudo.extraConfig;
          sessionVars = studio.home.sessionVariablesPackage;
          # darwin の derivation を Linux で build しないよう、context を外して本文だけを使う
          plain = builtins.unsafeDiscardStringContext;
          startupFile =
            name:
            pkgs.writeText "studio-${name}" (
              builtins.replaceStrings
                [ (plain "${sessionVars}/etc/profile.d/hm-session-vars.sh") ]
                [ "$HOME/hm-session-vars.sh" ]
                (plain studio.home.file."./.${name}".text)
            );
          forwardsAgent = lib.filter (n: airSsh.${n}.data ? ForwardAgent) (builtins.attrNames airSsh);
        in
        assert forwardsAgent == [ "mac-studio" ];
        assert lib.hasInfix ''env_keep += "SSH_AUTH_SOCK"'' sudoers;
        assert !(lib.hasInfix "SSH_AUTH_SOCK" studio.home.file."./.zshrc".text);
        pkgs.runCommand "ssh-forwarded-agent-test" { } ''
          mkdir home
          cp ${startupFile "zshenv"} home/.zshenv
          cp ${startupFile "zprofile"} home/.zprofile
          cp ${pkgs.writeText "studio-hm-session-vars" (plain sessionVars.text)} home/hm-session-vars.sh
          ${pkgs.bash}/bin/bash ${./tests/ssh-forwarded-agent.sh} ${pkgs.zsh}/bin/zsh "$PWD/home" \
            ${lib.escapeShellArg "${studio.home.homeDirectory}/.local/state/ssh-agent.sock"} \
            ${lib.escapeShellArg studio.home.sessionVariables.SSH_SIGN_AUTH_SOCK}
          touch "$out"
        '';
      launchdAuditCheckFor =
        system:
        let
          pkgs = pkgsFor system;
          lib = pkgs.lib;
          labels = launchdKnownLabels;
          knownText = lib.concatStringsSep "\n" labels;
          known = lib.escapeShellArg knownText;
          script = launchdAuditScriptFor system;
          wrapper = script.text;
        in
        assert lib.elem "dev.egahika.ssh-agent" labels;
        assert lib.elem "dev.egahika.ssh-add" labels;
        assert lib.elem "dev.egahika.ssh-sign-agent" labels;
        assert lib.elem "dev.egahika.ssh-sign-add" labels;
        pkgs.runCommand "launchd-audit-test"
          {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
              pkgs.gawk
              pkgs.gnugrep
            ];
            passthru = {
              generatedWrapper = wrapper;
              generatedKnownLabels = knownText;
            };
          }
          ''
            cat > "$TMPDIR/launchd-audit-wrapper" <<'WRAPPER'
            ${wrapper}
            WRAPPER
            ${pkgs.bash}/bin/bash ${./tests/launchd-audit.sh} ${known} "$TMPDIR/launchd-audit-wrapper"
            touch "$out"
          '';
      aquaPolicyCheckFor =
        system:
        let
          pkgs = pkgsFor system;
        in
        pkgs.runCommand "aqua-policy"
          {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
              pkgs.gnugrep
              pkgs.yq-go
            ];
          }
          ''
            mkdir -p scripts tests modules/programs
            cp ${./scripts/aqua-policy-check.sh} scripts/aqua-policy-check.sh
            cp ${./tests/aqua-policy.sh} tests/aqua-policy.sh
            cp -r ${./modules/programs/aqua} modules/programs/aqua
            bash tests/aqua-policy.sh
            touch "$out"
          '';
      darwinEvalCheckFor =
        system:
        let
          pkgs = pkgsFor system;
        in
        builtins.seq (mkDarwin system).system.drvPath (pkgs.runCommand "darwin-eval" { } "touch $out");
      homeEvalCheckFor =
        system:
        let
          pkgs = pkgsFor system;
        in
        builtins.seq (mkHome system "macbook-air").activationPackage.drvPath (
          pkgs.runCommand "home-eval" { } "touch $out"
        );
      noHomebrewCheckFor =
        system:
        let
          pkgs = pkgsFor system;
        in
        pkgs.runCommand "no-homebrew" { nativeBuildInputs = [ pkgs.ripgrep ]; } ''
          manager=brew
          if rg -n "home$manager[[:space:]]*=|/opt/home$manager|$manager (install|uninstall|bundle)" ${self}; then
            echo "Homebrew operational dependency is forbidden" >&2
            exit 1
          fi
          test ! -e ${self}/modules/darwin/homebrew.nix
          touch "$out"
        '';
    in
    {
      darwinConfigurations.hikae = mkDarwin "aarch64-darwin";
      nixosConfigurations = {
        ms-a2 = msA2;
        inherit wsl;
      };
      packages.x86_64-linux.ms-a2-installer-iso = msA2Installer.config.system.build.isoImage;
      darwinConfigurations.mac-studio = mkDarwinHost "aarch64-darwin" ./hosts/mac-studio/default.nix;
      homeConfigurations = {
        hikae = (mkHome "aarch64-darwin" "macbook-air").extendModules {
          modules = [
            {
              dotfiles = {
                ssh.sudoAgentForward = true;
                ghtkn.readonly = true;
                aws.enable = false;
                cloudflare.enable = false;
                browserAuth.approver.enable = true;
              };
            }
            (
              { lib, ... }:
              {
                # 開発機に readonly の ghtkn を置くと GitHub へ書けなくなるため Mac Studio では拒否する
                home.activation.refuseMacStudio = lib.hm.dag.entryBefore [ "checkLinkTargets" ] ''
                  if [ "$(/usr/sbin/scutil --get LocalHostName 2>/dev/null)" = Mac-Studio ]; then
                    echo "homeConfigurations.hikae is the macbook-air thin client; use homeConfigurations.\"hikae@mac-studio\" on Mac-Studio" >&2
                    exit 1
                  fi
                '';
              }
            )
          ];
        };
        "hikae@mac-studio" = mkStudioHome;
        "hikae@wsl" = (mkHome "x86_64-linux" "wsl").extendModules {
          modules = [ ./hosts/wsl/home.nix ];
        };
      };

      formatter = nixpkgs.lib.genAttrs [ "aarch64-darwin" "aarch64-linux" "x86_64-linux" ] (
        system: (treefmtFor system).config.build.wrapper
      );

      apps = nixpkgs.lib.genAttrs [ "aarch64-darwin" "aarch64-linux" "x86_64-linux" ] (
        system:
        {
          audit = auditAppFor system;
          launchd-audit = launchdAuditAppFor system;
          skills-audit = skillsAuditAppFor system;
          telemetry-audit = telemetryAuditAppFor system;
          lint = lintAppFor system;
          substitutable-gate = substitutableGateAppFor system;
          update = updateAppFor system;
          xdg-audit = xdgAuditAppFor system;
        }
        // nixpkgs.lib.optionalAttrs (system == "aarch64-darwin") {
          switch = switchAppFor system;
        }
      );

      checks = {
        aarch64-linux = {
          launchd-audit = launchdAuditCheckFor "aarch64-linux";
          skills-audit = skillsAuditCheckFor "aarch64-linux";
          telemetry-scan = telemetryScanCheckFor "aarch64-linux";
          aqua-policy = aquaPolicyCheckFor "aarch64-linux";
          build = (mkHome "aarch64-linux" "ms-a2").activationPackage;
          formatting = (treefmtFor "aarch64-linux").config.build.check self;
          mel = melFor "aarch64-linux";
          brew-free = noHomebrewCheckFor "aarch64-linux";
          "xdg-entries-guards" = xdgGuardCheckFor "aarch64-linux";
        };
        x86_64-linux = {
          # ms-a2 は信頼区分が低いので、手元の sudo 鍵を信頼させない (docs/security/threat-model.md F1)
          ms-a2-no-sudo-agent =
            assert !(msA2.config.environment.etc ? "ssh/air-studio-sudo.pub");
            assert !msA2.config.security.pam.sshAgentAuth.enable;
            msA2.pkgs.writeText "ms-a2-no-sudo-agent" "ok";
          # 鍵ファイルが無い・空のとき pam_rssh は失敗を返す。sufficient なら失敗しても次の pam_tid とパスワードへ進む
          mac-studio-sudo-agent =
            let
              studio = self.darwinConfigurations.mac-studio;
              air = self.darwinConfigurations.hikae;
              sudoLocal = host: host.config.security.pam.services.sudo_local.text;
              managedEtc = map (e: e.target) (builtins.attrValues studio.config.environment.etc);
            in
            assert
              sudoLocal studio == ''
                auth       optional       ${studio.pkgs.pam-reattach}/lib/pam/pam_reattach.so ignore_ssh
                auth       sufficient     ${studio.pkgs.pam_rssh}/lib/libpam_rssh.dylib auth_key_file=/etc/ssh/air-studio-sudo.pub
                auth       sufficient     pam_tid.so
              '';
            assert !(builtins.elem "ssh/air-studio-sudo.pub" managedEtc);
            assert !(nixpkgs.lib.hasInfix "pam_rssh" (sudoLocal air));
            msA2.pkgs.writeText "mac-studio-sudo-agent" "ok";
          thin-client-no-aws =
            let
              air = self.homeConfigurations.hikae.config;
            in
            assert !(air.home.file ? ".aws/config");
            assert !(air.launchd.agents ? aws-cred-agent);
            msA2.pkgs.writeText "thin-client-no-aws" "ok";
          # 書き込み App (ghtkn-hikae / ops) はシンクライアントに置かず、ops agent は sandbox から届かない (threat-model F7)
          ghtkn-app-tiers =
            let
              air = self.homeConfigurations.hikae.config;
              studio = self.homeConfigurations."hikae@mac-studio".config;
              airYaml = air.xdg.configFile."ghtkn/ghtkn.yaml".text;
              studioYaml = studio.xdg.configFile."ghtkn/ghtkn.yaml".text;
              sandbox = (builtins.fromJSON studio.home.file.".config/claude/sandbox.json".text).sandbox;
              opsDir = builtins.dirOf studio.dotfiles.ghtkn.opsSocket;
              hasInfix = nixpkgs.lib.hasInfix;
            in
            assert air.dotfiles.ghtkn.readonly && !air.dotfiles.ghtkn.ops.enable;
            assert !(air.launchd.agents ? ghtkn-ops-agent);
            assert !(hasInfix "Iv23li4HDmrucWZqsdP4" airYaml) && !(hasInfix "Iv23li38Or76gNJho0xE" airYaml);
            assert studio.dotfiles.ghtkn.ops.enable && studio.launchd.agents ? ghtkn-ops-agent;
            assert !(hasInfix "Iv23li38Or76gNJho0xE" studioYaml);
            assert !(builtins.elem studio.dotfiles.ghtkn.opsSocket sandbox.network.allowUnixSockets);
            assert !(builtins.any (p: hasInfix "ghtkn-ops" p) sandbox.network.allowUnixSockets);
            assert builtins.elem opsDir sandbox.filesystem.denyRead;
            assert builtins.elem opsDir sandbox.filesystem.denyWrite;
            msA2.pkgs.writeText "ghtkn-app-tiers" "ok";
          ms-a2-no-write-credentials =
            let
              hm = msA2.config.home-manager.users.hikae;
            in
            assert hm.dotfiles.ghtkn.readonly;
            assert !hm.dotfiles.ghtkn.ops.enable;
            assert !(hm.xdg.configFile ? "ghtkn-ops/ghtkn.yaml");
            assert !(hm.home.file ? ".aws/config");
            assert !hm.dotfiles.cloudflare.enable;
            msA2.pkgs.writeText "ms-a2-no-write-credentials" "ok";
          # env file に environment secret 以外があれば runner を起動させない (threat-model F3)
          ms-a2-claude-runner-env =
            let
              service = msA2.config.systemd.services.claude-self-hosted-runner.serviceConfig;
            in
            assert
              service.ExecCondition
              == "+${msA2.pkgs.bash}/bin/bash ${./hosts/ms-a2/claude-runner-env.sh} ${service.EnvironmentFile}";
            msA2.pkgs.writeText "ms-a2-claude-runner-env" "ok";
          thin-client-no-cloudflare =
            let
              air = self.homeConfigurations.hikae.config;
              studio = self.homeConfigurations."hikae@mac-studio".config;
            in
            assert !air.dotfiles.cloudflare.enable;
            assert air.home.activation ? purgeCloudflareSession;
            assert studio.dotfiles.cloudflare.enable;
            msA2.pkgs.writeText "thin-client-no-cloudflare" "ok";
          # vault を開くのはシンクライアントだけ。開発機には拡張だけを置く (threat-model F13)
          browser-auth-tiers =
            let
              air = self.homeConfigurations.hikae.config;
              studio = self.homeConfigurations."hikae@mac-studio".config;
            in
            assert air.launchd.agents ? browser-auth-approver;
            assert !(studio.launchd.agents ? browser-auth-approver);
            assert studio.dotfiles.browserAuth.bridge.enable && !air.dotfiles.browserAuth.bridge.enable;
            msA2.pkgs.writeText "browser-auth-tiers" "ok";
          # DPAPI の保管値と解除 helper は WSL だけに置き、sandbox から読ませない
          ghtkn-dpapi-wsl-only =
            let
              wslHome = self.homeConfigurations."hikae@wsl".config;
              studio = self.homeConfigurations."hikae@mac-studio".config;
              dir = wslHome.dotfiles.ghtkn.dpapi.dir;
              sandboxOf = c: (builtins.fromJSON c.home.file.".config/claude/sandbox.json".text).sandbox;
              fs = (sandboxOf wslHome).filesystem;
              hasInfix = nixpkgs.lib.hasInfix;
            in
            assert wslHome.home.file ? "${dir}/ghtkn-unlock";
            assert builtins.elem dir fs.denyRead && builtins.elem dir fs.denyWrite;
            assert !studio.dotfiles.ghtkn.dpapi.enable;
            assert !(builtins.any (hasInfix "ghtkn-dpapi") (builtins.attrNames studio.home.file));
            assert !(builtins.any (hasInfix "ghtkn-dpapi") (sandboxOf studio).filesystem.denyRead);
            msA2.pkgs.writeText "ghtkn-dpapi-wsl-only" "ok";
          # agent の後に 1 回だけ解除し、失敗や待機が agent の起動と login を妨げない
          ghtkn-unlock-unit =
            let
              wslHome = self.homeConfigurations."hikae@wsl".config;
              inherit (wslHome.systemd.user) services;
              agent = services.ghtkn-agent;
              unlock = services.ghtkn-unlock;
              agentUnit = "ghtkn-agent.service";
              unlockUnit = "ghtkn-unlock.service";
              msA2Services = msA2.config.home-manager.users.hikae.systemd.user.services;
            in
            assert unlock.Unit.After == [ agentUnit ];
            assert unlock.Install.WantedBy == [ agentUnit ];
            assert unlock.Service.Type == "oneshot";
            assert unlock.Service ? ExecStartPre && unlock.Service ? TimeoutStartSec;
            assert !(unlock.Service ? Restart) && !(unlock.Service ? RemainAfterExit);
            assert
              nixpkgs.lib.toList unlock.Service.ExecStart == [
                "${wslHome.dotfiles.ghtkn.dpapi.dir}/ghtkn-unlock unlock"
              ];
            assert agent.Install.WantedBy == [ "default.target" ];
            assert
              !(builtins.any (k: builtins.elem unlockUnit (nixpkgs.lib.toList (agent.Unit.${k} or [ ]))) [
                "Requires"
                "BindsTo"
                "After"
              ]);
            assert !(msA2Services ? ghtkn-unlock);
            msA2.pkgs.writeText "ghtkn-unlock-unit" "ok";
          # fetch.prune は `git fetch origin main:refs/remotes/origin/main` で origin/main を消す (tests/git-fetch-prune.sh)
          git-no-fetch-prune =
            let
              homes = map (h: h.config) (builtins.attrValues self.homeConfigurations) ++ [
                msA2.config.home-manager.users.hikae
              ];
            in
            assert builtins.all (c: !(c.programs.git.iniContent.fetch.prune or false)) homes;
            msA2.pkgs.writeText "git-no-fetch-prune" "ok";
          launchd-audit = launchdAuditCheckFor "x86_64-linux";
          skills-audit = skillsAuditCheckFor "x86_64-linux";
          telemetry-scan = telemetryScanCheckFor "x86_64-linux";
          ssh-forwarded-agent = sshForwardedAgentCheckFor "x86_64-linux";
          aqua-policy = aquaPolicyCheckFor "x86_64-linux";
          build = (mkHome "x86_64-linux" "ms-a2").activationPackage;
          formatting = (treefmtFor "x86_64-linux").config.build.check self;
          mel = melFor "x86_64-linux";
          brew-free = noHomebrewCheckFor "x86_64-linux";
          "xdg-entries-guards" = xdgGuardCheckFor "x86_64-linux";
          ms-a2-eval = builtins.seq msA2.config.system.build.toplevel.drvPath (
            (pkgsFor "x86_64-linux").runCommand "ms-a2-eval" { } "touch $out"
          );
          wsl-eval = builtins.seq wsl.config.system.build.toplevel.drvPath (
            (pkgsFor "x86_64-linux").runCommand "wsl-eval" { } "touch $out"
          );
        };
        # ローカルの `nix flake check` でも guard を走らせる (CI は x86_64-linux 側を回す)
        aarch64-darwin = {
          launchd-audit = launchdAuditCheckFor "aarch64-darwin";
          skills-audit = skillsAuditCheckFor "aarch64-darwin";
          telemetry-scan = telemetryScanCheckFor "aarch64-darwin";
          ssh-forwarded-agent = sshForwardedAgentCheckFor "aarch64-darwin";
          aqua-policy = aquaPolicyCheckFor "aarch64-darwin";
          "xdg-entries-guards" = xdgGuardCheckFor "aarch64-darwin";
          "darwin-eval" = darwinEvalCheckFor "aarch64-darwin";
          "home-eval" = homeEvalCheckFor "aarch64-darwin";
          brew-free = noHomebrewCheckFor "aarch64-darwin";
        };
      };
    };
}
