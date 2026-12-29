# ds4f (FP4、213 GB) と d3-mini は macOS 既定の GPU 上限 (メモリの約 3/4) に収まらない。sysctl は再起動で戻るため boot 時に設定する
_:

{
  launchd.daemons.gpu-memory-limit.serviceConfig = {
    Label = "dev.egahika.gpu-memory-limit";
    ProgramArguments = [
      "/usr/sbin/sysctl"
      "iogpu.wired_limit_mb=229376"
    ];
    RunAtLoad = true;
  };
}
