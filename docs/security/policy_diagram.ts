const graph = String.raw`digraph policy {
graph [label="権限ポリシー: 人間 / AI / 端末 / AWS / Cloudflare" labelloc=t fontname="Hiragino Sans" fontsize=20 pad=0.5 nodesep=0.6 ranksep=1 splines=ortho forcelabels=true]
node [shape=box style="rounded,filled" fillcolor=white fontname="Hiragino Sans" fontsize=12]
edge [fontname="Hiragino Sans" fontsize=11]
    subgraph cluster_40 { label="tailnet" style=rounded color=slategray
        subgraph cluster_41 { label="信頼: 高" style=rounded color=slategray
            subgraph cluster_42 { label="macbook-air" style=rounded color=slategray
                human [label="人間"]
                air [label="操作端末\nsudo 鍵"]
            }
            subgraph cluster_45 { label="mac-studio" style=rounded color=slategray
                studio [label="開発機\n認証情報あり"]
                ai [label="Claude Code / Codex"]
                ledger [label="ledger"]
                broker [label="AWS 認証\nread 系"]
                adminbroker [label="AWS 認証\n特権 (sandbox 外のみ)"]
                cflogin [label="Cloudflare login"]
            }
        }
        subgraph cluster_53 { label="信頼: 低" style=rounded color=slategray
            subgraph cluster_54 { label="ms-a2 tag:untrusted-dev" style=rounded color=slategray
                msa2 [label="開発機\n認証情報なし"]
                hikaevi [label="hikaevi"]
            }
        }
    }
    subgraph cluster_58 { label="AWS" style=rounded color=slategray
        subgraph cluster_59 { label="main 951872725222" style=rounded color=slategray
            ro [label="ReadOnly"]
            admin [label="Admin"]
            apply [label="apply"]
        }
        subgraph cluster_63 { label="sisaku-security 034111987897" style=rounded color=slategray
            sisaku [label="ReadOnly"]
        }
        subgraph cluster_65 { label="lab-seccamp26d2 931932531320" style=rounded color=slategray
            lab [label="apply"]
        }
    }
    subgraph cluster_68 { label="Cloudflare" style=rounded color=slategray
        cf [label="gh-intel.com\nzone / Access / Workers"]
    }
    gh [label="GitHub"]
    human -> air [color=darkgreen, xlabel="操作"]
    air -> studio [color=darkgreen, xlabel="操作"]
    air -> msa2 [color=darkgreen, xlabel="操作"]
    air -> ai [color=darkgreen, style="dotted", xlabel="依頼"]
    air -> ledger [color=darkgreen, style="dotted", xlabel="判断"]
    air -> hikaevi [color=darkgreen, style="dotted", xlabel="判断"]
    ai -> gh [color=darkgreen, xlabel="開発"]
    ledger -> gh [color=darkgreen, xlabel="開発"]
    hikaevi -> gh [color=darkgreen, xlabel="開発"]
    ai -> broker [color=darkgreen]
    ledger -> broker [color=darkgreen]
    broker -> ro [color=darkgreen]
    studio -> adminbroker [color=darkgreen, xlabel="host の terminal"]
    ledger -> adminbroker [color=darkgreen]
    ai -> adminbroker [color=gray, style="dashed", xlabel="✕ 接続できない"]
    adminbroker -> admin [color=firebrick]
    admin -> apply [color=firebrick]
    admin -> lab [color=firebrick]
    broker -> sisaku [color=darkgreen]
    studio -> cflogin [color=darkgreen]
    cflogin -> cf [color=darkgreen, xlabel="読み取り"]
    ai -> cflogin [color=gray, style="dashed", xlabel="✕ 読めない"]
    gh -> cf [color=firebrick, xlabel="IaC CI"]
    msa2 -> studio [color=gray, style="dashed", xlabel="✕ 書込禁止"]
}`;
const result = Bun.spawnSync(
  ["dot", "-Tpng", "-o", import.meta.dir + "/policy.png"],
  { stdin: Buffer.from(graph), stderr: "inherit" },
);
if (!result.success) process.exit(1);
