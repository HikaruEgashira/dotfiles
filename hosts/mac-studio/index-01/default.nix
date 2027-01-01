{ lib, pkgs, ... }:

let
  # launchd の起動引数を同じ store パスに保ち、受信中の再起動を避ける。
  receiver = builtins.path {
    path = ./receiver.py;
    name = "versailles-index.py";
  };
  serve = "${pkgs.python3}/bin/python3 -IB ${./serve.py}";
in
{
  launchd.agents.versailles-index = {
    enable = true;
    config = {
      Label = "dev.egahika.versailles-index";
      ProcessType = "Background";
      ProgramArguments = [
        "${pkgs.python3}/bin/python3"
        "-I"
        "-B"
        "${receiver}"
        "${pkgs.ffmpeg}/bin/ffmpeg"
      ];
      RunAtLoad = true;
      KeepAlive = true;
      Umask = 63;
    };
  };

  # 手元で経路を解除した後、次の Home Manager 適用で復活させない。
  home.activation.versaillesIndexServe = lib.hm.dag.entryAfter [ "setupLaunchAgents" ] ''
    (
      state="$HOME/.local/state/versailles-index"
      if [ -n "''${DRY_RUN_CMD:-}" ]; then
        exit 0
      fi
      for attempt in {1..10}; do
        if [ -d "$state" ] && [ ! -L "$state" ] && [ -O "$state" ]; then
          break
        fi
        /bin/sleep 1
      done
      if [ ! -d "$state" ] || [ -L "$state" ] || [ ! -O "$state" ]; then
        echo "Index 01: receiver is not ready, skipping Serve setup" >&2
        exit 0
      fi
      marker="$state/serve-configured"
      if [ ! -e "$marker" ]; then
        if ! run ${serve} add >&2; then
          echo "Index 01: could not confirm the private Serve mount" >&2
          exit 0
        fi
        run /bin/mkdir -m 700 "$marker"
      fi
      if [ -d "$marker" ] && [ ! -L "$marker" ] && [ -O "$marker" ] && [ ! -e "$marker/verified" ]; then
        if run ${serve} verify >&2; then
          run /bin/mkdir -m 700 "$marker/verified"
        else
          echo "Index 01: HTTPS verification failed, Serve configuration left unchanged" >&2
        fi
      fi
    )
  '';
}
