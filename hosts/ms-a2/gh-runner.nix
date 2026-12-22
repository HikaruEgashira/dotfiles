# HikaruEgashira・plenoai・gh-intel の self-hosted runner ホスト。仕組みは nix-ephemeral-runner の NixOS module にあり、
# ここではこのホストの容量と接続先だけを宣言する。broker と queue は iac-aws projects/github-runners (local-broker.tf)。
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

    # 秘密ではない。iac-aws projects/github-runners の terraform output local_broker
    broker = {
      region = "ap-northeast-1";
      url = "https://ko6jpcgsic57fowjgj3hceeg340zulxw.lambda-url.ap-northeast-1.on.aws/";
      queueUrl = "https://sqs.ap-northeast-1.amazonaws.com/951872725222/hikae-runners-local-queued";
      trustAnchorArn = "arn:aws:rolesanywhere:ap-northeast-1:951872725222:trust-anchor/a4730e6c-c246-4e3e-ac33-3ad4d2c0c50f";
      profileArn = "arn:aws:rolesanywhere:ap-northeast-1:951872725222:profile/046c5d13-7bde-4e26-89ff-4edff541c6a4";
      roleArn = "arn:aws:iam::951872725222:role/hikae-runners-local-host";
    };
  };
}
