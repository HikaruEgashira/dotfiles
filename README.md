# dotfiles

hikae's development environment, declared so that any machine can be rebuilt from this repository alone.

## Intent

- **Reproducible.** Every package, setting, and background service is declared in a Nix flake. A new or wiped machine reaches the same state from one command; nothing is configured by hand.
- **Verifiable supply chain.** Software comes from binary caches, checksummed releases, or signed upstream installers. Local source builds are limited to [documented exceptions](scripts/substitutable-gate-allow.txt).
- **Gated distribution.** Every change to `main` gets the full CI run once, after the merge, and a system change on a Mac needs provenance signed by the owner.
- **Least privilege by trust tier.** Machines, humans, AI agents, and AWS accounts each get only the access their role needs. A machine assumed compromised can never write to a trusted one. See the [threat model](docs/security/threat-model.md) and [policy diagram](docs/security/policy.png).
- **No standing secrets.** Credentials are short-lived and brokered; secrets are encrypted at rest and handed only to the repository that needs them.
- **Self-maintaining.** Inputs update on demand behind a CI gate, machines pull `main` daily, and audits report drift instead of letting it accumulate.
- **Safe for agents.** Interactive agents act on a human's request. Autonomous agents (`ledger` on mac-studio, `hikaevi` on ms-a2) run without instructions and involve a human only for decisions. Agents share centrally managed instructions and hold no long-lived credentials.

![Permission policy across humans, agents, machines, and AWS](docs/security/policy.png)

## Machines

| Machine     | Role                                                                                 |
| ----------- | ------------------------------------------------------------------------------------ |
| macbook-air | Thin client; the entry point a human operates. No toolchains (`dotfiles.thinClient`) |
| mac-studio  | Development machine that holds credentials                                           |
| ms-a2       | Credential-free machine for CI and experiments; runs the autonomous agent `hikaevi`  |

## Where to go next

- [AGENTS.md](AGENTS.md) — where each kind of change belongs and repository conventions
- [Mac Studio](hosts/mac-studio/README.md) — host configuration, deployment, and local services
- [docs/operations.md](docs/operations.md) — operational procedures: install, daily operation, troubleshooting, recovery
- [docs/security/](docs/security/) — trust tiers and threat model
