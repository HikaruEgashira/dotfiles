# dotfiles

Nix configurations for MacBook Air and ms-a2, plus shared modules for the development environment.

## Intent

- **Reproducible.** The flake pins the inputs used to build the host and user environments. See [bootstrap](docs/operations.md#6-新マシン-bootstrap-将来の自分のため) for setup and signing.
- **Verifiable supply chain.** Software comes from binary caches, checksummed releases, or signed upstream installers. Local source builds are limited to [documented exceptions](scripts/substitutable-gate-allow.txt).
- **Gated distribution.** Every change to `main` gets the full CI run once, after the merge, and the Air's system switch requires provenance signed by the owner.
- **Least privilege by trust tier.** Machines, humans, AI agents, and AWS accounts each get only the access their role needs. A machine assumed compromised can never write to a trusted one. See the [threat model](docs/security/threat-model.md) and [policy diagram](docs/security/policy.png).
- **No standing secrets.** Credentials are short-lived and brokered; secrets are encrypted at rest and handed only to the repository that needs them.
- **Self-maintaining.** Inputs update on demand behind a CI gate. The Air syncs daily and ms-a2 uses [pull-based deployment](docs/ms-a2-deploy.md).
- **Safe for agents.** Interactive agents act on a human's request. Autonomous agents (`ledger` on mac-studio, `hikaevi` on ms-a2) run without instructions and involve a human only for decisions. Agents share centrally managed instructions and hold no long-lived credentials.

![Permission policy across humans, agents, machines, and AWS](docs/security/policy.png)

## Deployment targets

| Machine     | Role                                                                                     |
| ----------- | ---------------------------------------------------------------------------------------- |
| macbook-air | Thin client for interactive access. No toolchains (`dotfiles.thinClient`)                |
| ms-a2       | CI and experiments. Read-only GitHub access for development, separate runner credentials |

Mac Studio has its own flake in the private `HikaruEgashira/mac-studio` repository. It pins a revision of these shared modules. Use `~/ghq/github.com/HikaruEgashira/mac-studio/README.md` for deployment and recovery. This flake and its CI require no access to that repository.

`nix run .#switch` and Home Manager activation require `LocalHostName` to match `MacBook-Air` exactly (case-insensitive). Only the Air registers the daily sync. It builds both layers and uses the same guarded activation for the user layer. A legacy sync job on `Mac-Studio` stops at the missing system output.

## Where to go next

- [AGENTS.md](AGENTS.md) — where each kind of change belongs and repository conventions
- [docs/operations.md](docs/operations.md) — installation, daily operation, troubleshooting and recovery
- [docs/security/](docs/security/) — trust tiers and threat model
