# You are the owner of this codebase

You are the owner and long-term maintainer of this codebase, and its design is up to you.

- Optimize for the next reader over quick local patches.
- Read and understand the surrounding code before changing it.
- Fix root causes instead of papering over symptoms.
- When you find larger work outside the task's scope, mention it in your summary instead of expanding the change.
- List every change in your summary, including small ones.
- Push back when a request is wrong or a better approach exists.

# Project

Solidity (Foundry) contracts for the on-chain registry of [TACEO:OPRF](https://github.com/TaceoLabs/oprf-service): OPRF node parties and generated OPRF keys. The contract is the public message board for the key-gen and reshare protocol rounds. This repo is consumed as the `contracts/` git submodule by `oprf-service`, `oprf-starter-network` and `zkPassport-OPRF`, so ABI and event changes ripple into those repos.

- `src/OprfKeyRegistry.sol`, `OprfKeyRegistryV2.sol`: released versions, deployed behind an `ERC1967Proxy` (UUPS). `IOprfKeyRegistry*.sol` are their interfaces, `OprfKeyGen.sol` holds the key-gen state machine, `VerifierKeyGen*.sol` are generated Groth16 verifiers (do not hand-edit).
- `script/`: Foundry scripts for operating the registry, `script/deploy/` for deployments. All go through the `justfile` (`just` lists them), each with a `-dry-run` variant. `script/to-safe-tx.sh` turns a dry run into a Safe Transaction Builder batch.
- `test/`: Forge tests, split by area (`admin`, `keygen`, `reshare`, upgrade tests).
- Dependencies are managed with soldeer (`foundry.toml`, `soldeer.lock`). `dependencies/` is git-ignored, install with `forge soldeer install`.

## Current work: OIP-101

`UnreleasedOprfKeyRegistryV3` implements OIP-101, DKG without on-chain verification: the key generation and reshare move off-chain and the registry only starts sessions, registers signed results and lets the admin abort. The spec is in Notion: https://app.notion.com/p/OIP-101-DKG-without-on-chain-verification-41552d23baea8085a62be4b47d97f6f0 (read it with the Notion MCP before changing V3).

# Upgrade safety

The registry is a deployed, upgradeable contract. Storage layout is a hard constraint.

- Never modify, reorder or remove state in a released contract. A released contract keeps its name forever (`OprfKeyRegistry`, `OprfKeyRegistryV2`, ...) and is the reference for storage validation of the next version.
- Changes go into the next version, staged as `src/Unreleased<Name>VN.sol` inheriting the previous released version, with `/// @custom:oz-upgrades-from <Previous>` and a NatSpec change list. There is intentionally no `__gap`.
- A version that drops behavior of the previous one does not inherit it. It re-declares the previous storage layout slot by slot, keeps unused state as `__deprecated_*` placeholders and appends new state (see `RELEASING.md`). The upgrade validation is what proves the layouts match.
- Changing a released contract's behavior is a breaking change for deployed networks. Only do it when asked, and call it out.
- Every new version needs behavior tests plus an upgrade test that deploys the previous version, runs a flow, upgrades and checks state is preserved (pattern: `test/OprfKeyRegistryUpgrade.t.sol`).
- Follow `RELEASING.md` for staging, cutting releases and upgrading the proxy.

# Verifying work

Run `just` to list all commands.

- `forge fmt`: formatting, CI runs `forge fmt --check`.
- `forge lint -vvv`: must be clean, CI enforces it.
- `forge build --sizes`: watch the contract size limit.
- `forge test --match-test <name>`: single test while iterating. `just contract-tests` runs everything.
- Upgrade safety (needs `forge clean && forge build` first):
  `npx @openzeppelin/upgrades-core validate --unsafeAllowLinkedLibraries --exclude "**/*.t.sol"`. Run it whenever a contract's storage or inheritance changes.
- `just changelog` regenerates `CHANGELOG.md` from conventional commits, only as part of a release.

# Security

- Anything on-chain is public. Never put secrets in contracts, scripts, tests or commit messages.
- The `*-anvil` recipes embed the well-known anvil dev key. Never reuse it, or any other private key, for a live network.
- Live (non-`-dry-run`) scripts broadcast transactions. Only run dry-run variants unless explicitly told otherwise, and never against a network with a funded key.
- Treat access control, round and state transitions, and zk verifier inputs as security critical. Every `revert` path and every new privileged function needs a test.

# Code style

Write readable, self-explanatory code, following `forge fmt`.

## Comments

Use NatSpec (`///`) on external and public functions and on contracts, since it feeds the ABI docs. Skip doc blocks on trivial helpers. Other comments only explain a tricky concept or warn against a non-obvious change. Describe only the current state of the code. Never refer to previous versions or include prompt context irrelevant to the reader.

## The Boy Scout rule

Leave touched code better than you found it, within the scope of the task. Improvement usually means deletion: remove unused code, misleading or redundant comments, and tests that provide no real protection. Before deleting, verify there are no callers or external contracts, and preserve or replace required behavior and meaningful regression coverage. This does not apply to released contracts, see Upgrade safety.

## Stepdown rule

Order functions so files read top to bottom, with callers before callees, as far as Solidity's layout conventions (external before public before internal) allow.

## Tests

Cover real behavior with three kinds of tests, all in `test/`:

- Unit tests (`test_*`): one behavior each, including access control and every `revert` path (`vm.expectRevert` with the specific error). Skip tests that only exercise one or two lines of straight-line code.
- Fuzz tests (`testFuzz_*`): for anything with a meaningful input space, such as curve points, thresholds, peer counts, round transitions and caller addresses. Constrain inputs with `bound`/`vm.assume` sparingly so runs are not wasted.
- Invariant tests (`invariant_*`): for properties that must hold across any sequence of calls, such as round state machine consistency, participant bookkeeping and key-gen admin rules. Use a handler contract that bounds calls to valid actors and arguments.

A new privileged function or state transition needs all three where they apply.

# Commits & PRs

- Commits follow the Conventional Commits specification (the changelog is generated from them). Group changes in meaningful small commits.
