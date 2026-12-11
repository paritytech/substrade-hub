> [!WARNING]
> The following is a proof-of-concept. This open source code is provided for research, experimentation, and developer education only. This code has not been audited, is actively experimental, and may contain bugs, vulnerabilities, or incomplete features. Use at your own risk and obtain legal advice as appropriate - DYOR.
>
> Parity doesn’t deploy the code but may update it based on community feedback.
>
> If you experience problems with any product or service that was built on or deployed from this code, you should contact the third party who deployed the code in its amended form, not Parity.


# SubsTrade Hub

A fully on-chain **Decentralized Limit Order Book** for [Polkadot Asset Hub](https://docs.polkadot.com/smart-contracts/), built with Solidity on [pallet-revive](https://docs.polkadot.com/polkadot-protocol/smart-contract-basics/). Natively multi-chain, traders on any Polkadot parachain can place and settle orders via [XCM](https://docs.polkadot.com/parachains/interoperability/get-started/) in a single extrinsic, without bridging tokens manually or managing accounts on Asset Hub.

## What is a DLOB?

A **Decentralized Limit Order Book (DLOB)** is a trading mechanism where buyers and sellers submit orders at specific prices, and a matching engine pairs them together, all running on-chain with no centralized intermediary.

Unlike AMMs (Automated Market Makers) that use liquidity pools and bonding curves, a DLOB works like a traditional exchange order book:

- **Buyers** post bids: "I want to buy 100 tokens at $1.50 each"
- **Sellers** post asks: "I want to sell 200 tokens at $1.55 each"
- When a bid price meets or exceeds an ask price, the **matching engine** fills the trade
- Unfilled orders **rest on the book** until matched, cancelled, or expired

This gives traders precise control over execution price, supports true price discovery, and avoids the slippage and impermanent loss inherent in AMM designs.

See [how it works](contracts/docs/how-it-works.md) for the full cross-chain flow, order lifecycle, and feature details.

## Repository Structure

```
substrade-hub/
├── apps/                  # Frontend applications
│   └── trade/             # Trading UI (React + Vite)
├── contracts/             # Foundry project (Solidity smart contracts)
│   ├── src/               # DLOB, DLOBFactory, libraries
│   ├── test/              # Forge unit, fuzz, and invariant tests
│   ├── script/            # Deployment scripts (Solidity)
│   ├── scripts/           # Operational scripts (JS)
│   ├── lib/               # Dependencies (forge-std, OpenZeppelin)
│   └── docs/              # Contract documentation
├── e2e/                   # Rust E2E tests (xcm-emulator)
├── release-notes/         # Intro text of each release, by version
├── patches/               # pnpm patches for dependencies
├── .github/workflows/     # CI, bootstrap, publish and release workflows
├── package.json           # Workspace root
├── pnpm-workspace.yaml    # pnpm workspace config
└── turbo.json             # Turborepo task runner
```

## Prerequisites

- [Node.js](https://nodejs.org/) 24, the version CI uses, and [pnpm](https://pnpm.io/installation) in
  the version the root `package.json` pins in `packageManager` (for scripts and trading UI)
- [Foundry for Polkadot](https://github.com/paritytech/foundry-polkadot) (for contracts)
- [Rust](https://rustup.rs/), only for the end-to-end tests (see the [e2e README](e2e/README.md))

The contracts import OpenZeppelin from a git submodule, so fetch it after cloning:

```bash
git submodule update --init --recursive
```

Install Foundry:

```bash
curl -L https://raw.githubusercontent.com/paritytech/foundry-polkadot/refs/heads/master/foundryup/install | bash
foundryup --install v1.5.1
```

CI uses v1.5.1, and `forge fmt` output differs between versions.

## Quick Start

The app targets one network at a time, picked by `VITE_NETWORK` from
[`apps/trade/src/config/networks.json`](apps/trade/src/config/networks.json). That file holds each
network's genesis, endpoints, dotNS name and contract addresses.

```bash
pnpm install

# Generate the chain types the app imports (again after every `papi update`)
pnpm --filter @substrade-hub/trade exec papi generate

# Start the trading UI against previewnet
cd apps/trade
VITE_NETWORK=previewnet pnpm dev
```

The app's commands and docs are indexed in [`apps/trade/README.md`](apps/trade/README.md).

### Bootstrapping a network

`contracts/scripts/bootstrap.mjs` rebuilds the demo on a network from scratch. It funds generated EVM
keys, creates the tUSD, tNVDA and tMU assets, deploys the DLOB factory and the tUSD faucet, creates the
tNVDA/tUSD and tMU/tUSD markets, seeds their order books, generates a trade history for the candle
chart, and writes the new addresses into `networks.json`. Run it again after a chain reset.

```bash
cd contracts
node scripts/bootstrap.mjs --network previewnet          # every step (about 20 minutes)
node scripts/bootstrap.mjs --network previewnet --only fund --fund <ss58>   # top up one more account
```

The funder pays native funds and administers the test assets, so it must hold PAS on that network
(about 425 PAS for a full run). The keys come from one of two places:

- **`DEPLOY_MNEMONIC`**: the funder is the mnemonic's root account and the EVM keys are derived from it,
  so the mnemonic alone recovers every key. Progress goes to `contracts/deployments/<network>.json`,
  which holds no secret and is committed. paseo-v2 runs this way, in CI only, through the Bootstrap
  network workflow (see [`apps/trade/docs/deploy.md`](apps/trade/docs/deploy.md)).
- **`FUNDER_URI`** (default `//Alice`, which holds PAS on previewnet) with random EVM keys. Progress and
  the keys go to `contracts/scripts/state/<network>.json`, which is gitignored. Without that
  file, a run generates new keys and deploys the whole demo again, which is the way to take over
  previewnet on another machine.

Steps are idempotent and record their progress, so an interrupted run resumes where it stopped. Run
`node scripts/bootstrap.mjs --help` for every option.

To deploy new contracts on a network and keep its accounts, test assets and faucet, back up the state
file, remove its `factory`, `markets`, `done` and `progress` entries, and run again: the run deploys a
new factory and markets, seeds them and creates their trade history. To start over, faucet included,
delete the state file instead.

A run rewrites the network's addresses in `networks.json`. Afterwards, update "Deployed contracts" in
[`apps/trade/docs/deploy.md`](apps/trade/docs/deploy.md), commit both files, and publish the app again
(see "CI publish" there) so that the published build reads the new contracts.

The factory step deploys the two libraries, the DLOB implementation and the factory one by one, and
records each in the state file (`libraries`, `implementation`, `factory`) as it lands. A recorded
contract is reused when its code matches the build (by masked codehash, and for the implementation the
libraries it links), and deployed again otherwise, so a stopped run resumes with the next contract.
Once a factory is recorded, the markets and their books belong to it, so it is kept: it, its
implementation and the libraries that implementation links must run this build, as a release checks
them, or the run stops and asks for the state file to be trimmed as above. A deploy that lands without
an eth-rpc receipt is found by the deployer's nonce and its code. A transaction still pending 10
minutes after it was sent stops the run; run it again once that transaction has landed or dropped.

To trade from the UI, connect an **EVM wallet** (MetaMask) or a **Substrate wallet** (SubWallet or
polkadot-js), and claim test tUSD from the faucet on the home page. Supported wallets, the one-time
network-metadata approval, and troubleshooting are documented in
[`apps/trade/docs/wallets.md`](apps/trade/docs/wallets.md).

## Contracts

Build, test, deploy, and architecture details: see [`contracts/README.md`](contracts/README.md).

## End-to-End Tests

Full Westend relay + Asset Hub + PenpalA network tests via `xcm-emulator`:

```bash
cd e2e && cargo test -- --nocapture
```

See the [e2e README](e2e/README.md) for what it needs and the test scenarios.

## Maintaining

- **Operations runbook:** [`apps/trade/docs/deploy.md`](apps/trade/docs/deploy.md) covers the deployed
  addresses, redeploying the contracts, publishing the app, cutting a release, what to do after a
  network reset, the access a maintainer needs and where each key lives.
- **Admin powers and custody:** [`contracts/docs/admin.md`](contracts/docs/admin.md).
- **Limitations and accepted trade-offs:** [KNOWN_ISSUES.md](KNOWN_ISSUES.md). Open work is tracked in
  the repository's GitHub issues.
- **Releases:** each `dot-vX.Y.Z` tag has a GitHub Release; its intro comes from
  `release-notes/<version>.md`.
- **Demo networks only.** The bootstrap and the deploy workflows are built for the two Paseo demo
  networks and are not production-ready, for key custody in particular.

What the project depends on outside this repository:

| Dependency | Used for |
|---|---|
| Paseo Asset Hub Previewnet and Paseo Asset Hub Next (endpoints in [`networks.json`](apps/trade/src/config/networks.json)) | The two demo networks. They are test networks that can be reset; a reset needs the steps in the runbook. |
| [foundry-polkadot](https://github.com/paritytech/foundry-polkadot) | Building, testing and deploying the contracts, pinned to one version in CI. |
| [bulletin-deploy](https://github.com/paritytech/bulletin-deploy) | Publishing the app to the Bulletin chain and pointing the dotNS name at it. Its environments (`preview`, `paseo-next-v2`) hold each network's Bulletin and dotNS endpoints. |
| dotNS | The names `substrade-hub.testnet` and `substrade-hub.paseo`, and the gateways that serve them. |
| [polkadot-sdk](https://github.com/paritytech/polkadot-sdk) `master` | The runtimes the e2e tests run, and the precompile interfaces under `contracts/src/interfaces/`. |
| [Paseo faucet](https://faucet.polkadot.io/) | PAS for the paseo-v2 owner account. Previewnet has no faucet: the bootstrap funds accounts from `//Alice`. |

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to report issues, open pull requests and run the checks.

## Security

Before deploying it for real use cases, you are responsible for:

- Reviewing the code yourself, we publish a reference, not a hardened production build
- Checking that the dependencies are up to date and free of known vulnerabilities
- Securing your own fork or deployment environment (keys, secrets, network configuration)
- Tracking the latest tagged release/commits for security fixes; older releases are not backported (exceptions might apply)

For Parity's security disclosure process, and Bug Bounty program, feel free to visit:  https://parity.io/bug-bounty

To report a vulnerability in this repository, see [SECURITY.md](SECURITY.md). Known limitations and
accepted trade-offs are listed in [KNOWN_ISSUES.md](KNOWN_ISSUES.md).

## License

Licensed under the MIT License. See [LICENSE](./LICENSE) and [NOTICE](./NOTICE). The polkadot-sdk precompile interfaces under `contracts/src/interfaces/` retain their upstream licence (the SPDX header in each file is authoritative).
