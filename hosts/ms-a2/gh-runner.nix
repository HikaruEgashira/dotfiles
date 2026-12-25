# HikaruEgashira・plenoai・gh-intel の self-hosted runner ホスト。仕組みは nix-ephemeral-runner の NixOS module にあり、
# ここではこのホストの容量と接続先だけを宣言する。broker と queue は gh-intel/gh-intel packages/github-runners (local-broker.tf)。
# ホストは GitHub のトークンを持たない。TPM 鍵 + IAM Roles Anywhere で broker だけを呼ぶ。
{ inputs, lib, ... }:
{
  imports = [ inputs.nix-ephemeral-runner.nixosModules.default ];

  nix.settings = {
    # runner は trusted にしない。ジョブは user namespace の中で動き、nix の daemon を信頼された利用者として使わない
    min-free = 10737418240;
    max-free = 32212254720;
  };

  services.ephemeral-runner = {
    enable = true;
    owners = [
      "HikaruEgashira"
      "plenoai"
      "gh-intel"
    ];
    labelPrefix = "hikae-";
    cpus = lib.range 0 31;

    # 60 GiB のうちジョブに 44 GiB。平常の実使用は 10–18 GiB なので、予約は上限ではなく実測に合わせる。
    # 詰めすぎは予約ではなく、slice の実使用と MemAvailable の実測で止まる
    memory.budgetGiB = 44;
    reservePerVcpuGiB = 0.75;
    # 起動直後の見込み。上限 (2 GiB/vCPU、agent 6 GiB) で数えると、実使用 13 GiB でも見込みだけで枠が埋まる
    growthPerVcpuGiB = 1;
    shared = {
      max = 48;
      reserveGiB = 0.5;
    };
    agent = {
      sizes = [
        2
        4
      ];
      reserveGiB = 1;
      growthGiB = 2; # 実測の anon は 0.4–2.2 GiB
    };
    gui.enable = true;
    pressure.ioFullAvg10Max = 10;

    priorityRepos = [ "gh-intel/*" ];
    repoCpuShare = 0.5;
    # hikaevi の修復ブランチがほかの repo の CI を待たせない
    branchCaps = [
      {
        repos = [
          "HikaruEgashira/hikaevi"
          "HikaruEgashira/hikaevi-personal"
          "gh-intel/hikaevi"
        ];
        branchPrefix = "hikaevi/issues-";
        max = 2;
      }
    ];
    metrics.repos = [
      "gh-intel/hikaevi"
      "HikaruEgashira/hikaevi-personal"
    ];

    base.extraSetup = "npm install -g --ignore-scripts @earendil-works/pi-coding-agent@1.2.0";

    # 秘密ではない。gh-intel/gh-intel packages/github-runners の terraform output local_broker
    # REPLACE_AFTER_APPLY の 3 つは apply で決まる。埋めるまで評価が落ち、ホストには適用されない
    broker = {
      region = "ap-northeast-1";
      url = throw "REPLACE_AFTER_APPLY: output local_broker.url";
      queueUrl = "https://sqs.ap-northeast-1.amazonaws.com/034111987897/gh-intel-runners-local-queued";
      trustAnchorArn = throw "REPLACE_AFTER_APPLY: output local_broker.trust_anchor_arn";
      profileArn = throw "REPLACE_AFTER_APPLY: output local_broker.profile_arn";
      roleArn = "arn:aws:iam::034111987897:role/gh-intel-runners/gh-intel-runners-local-host";
    };
  };
}
