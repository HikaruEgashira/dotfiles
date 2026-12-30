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

    base = {
      nodeVersion = "24";
      extraSetup = "npm install -g --ignore-scripts @earendil-works/pi-coding-agent@1.2.0";
    };

    # 秘密ではない。gh-intel/gh-intel packages/github-runners の terraform output local_broker
    broker = {
      region = "ap-northeast-1";
      url = "https://xw76qtdglfp7xo4idczbkjbmyu0vpuuz.lambda-url.ap-northeast-1.on.aws/";
      queueUrl = "https://sqs.ap-northeast-1.amazonaws.com/034111987897/gh-intel-runners-local-queued";
      trustAnchorArn = "arn:aws:rolesanywhere:ap-northeast-1:034111987897:trust-anchor/b8c7f6d4-2f83-4036-99a2-39a5cb171547";
      profileArn = "arn:aws:rolesanywhere:ap-northeast-1:034111987897:profile/2d6e6454-3db3-4195-b09c-5939b8fd6e4c";
      roleArn = "arn:aws:iam::034111987897:role/gh-intel-runners/gh-intel-runners-local-host";
    };
  };
}
