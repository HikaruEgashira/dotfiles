# ds4f と d3-mini の常駐分に、長い prompt を読む作業用メモリの余裕を加える。sysctl は再起動で戻るため boot 時に設定する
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
