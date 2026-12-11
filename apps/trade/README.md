# SubsTrade Hub: trading app

The trading UI for the DLOB contracts: React, Vite and TypeScript, talking to Asset Hub through
`polkadot-api` and `viem`. It runs standalone in a browser with an EVM or Substrate wallet, and inside
a Polkadot host as a `.dot` app, from the same build.

## Commands

Run `pnpm install` at the repository root first, then inside `apps/trade/`:

| Command | What it does |
|---|---|
| `pnpm exec papi generate` | Generates the chain types the app imports. Needed once after cloning and after every `papi update`. |
| `VITE_NETWORK=<network> pnpm dev` | Starts the dev server against a network of `src/config/networks.json` (`previewnet` or `paseo-v2`). |
| `VITE_NETWORK=<network> pnpm build` | Type-checks and builds `dist/`. |
| `pnpm test`, `pnpm lint`, `pnpm typecheck` | The checks CI runs. |
| `pnpm sync-abi` | Regenerates `src/abi/` from the contracts' build, after `forge build` in `contracts/`. |
| `VITE_NETWORK=<network> pnpm demo:host` | Wraps the running dev server in a local test host, to try host mode in a browser tab; see the wallets doc. |
| `pnpm deploy:dot` | Publishes `dist/` as a `.dot` app; see the deploy doc. |

`VITE_NETWORK` is required and has no default. [`.env.example`](.env.example) lists the variables;
copy it to `.env.local` to set them once.

## Docs

- [Deploying and operating](docs/deploy.md): deployed addresses, publishing, releases, network resets,
  access and keys.
- [Wallets](docs/wallets.md): supported wallets, how signing works in each mode, and troubleshooting.
- [Known issues](../../KNOWN_ISSUES.md) of the app and the contracts.
