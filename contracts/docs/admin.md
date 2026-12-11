[← Back to README](../README.md)

# Admin powers

One account, the factory's `admin`, holds every privileged power in the system. Markets read it from
the factory that created them (`factory.admin()`), so it governs every market at once. This page lists
what that account can do, what a compromised key could do with it, and how custody should be handled
before a production deployment.

## What the admin can do

| Power | Where | What it does | What a compromised key could do |
|---|---|---|---|
| `createMarket` | `DLOBFactory.sol` | Lists a market for a token pair, with its tick, minimum and maximum order size. | List markets for look-alike or worthless tokens. The app only shows markets quoted in the known quote token whose tokens share decimals. |
| `setMinCrossChainFee` | `DLOBFactory.sol` | Sets the DOT fee reserve a cross-chain order must carry, and each settlement takes, at most 10 of the native token, 10 DOT on Polkadot (`MAX_MIN_CROSS_CHAIN_FEE`). 0 disables new cross-chain orders. | Raise it to the cap, making cross-chain orders dearer. Set it back to 0 while cross-chain orders rest: their later fills wait as pending claims, which cannot settle until a fee is set again. |
| `setMarketCreationDeposit` | `DLOBFactory.sol` | Sets the deposit for a new market, at most 1,000 of the native token, 1,000 DOT on Polkadot (`MAX_MARKET_CREATION_DEPOSIT`). | Nothing beyond the admin's own market creation, which it controls anyway. |
| `transferAdmin` / `acceptAdmin` | `DLOBFactory.sol` | Hands every power on this page to another account, in two steps: the new account must call `acceptAdmin`. `transferAdmin(address(0))` cancels. | Hand the role to an account it controls. A mistyped address cannot receive it. |
| `setHalted` | `DLOBFactory.sol` | Stops (or resumes) new orders on every market. Cancelling, reducing, claiming and withdrawing stay open. | Stop all trading until it is resumed. Users can still take their orders and funds out. |
| `adminRedirectClaim` | `DLOB.sol` | Sends any pending claim to any parachain and beneficiary. | **Redirect every pending claim to itself.** This is the largest power in the system. |
| `sweepOrphanedDot` | `DLOB.sol` | Sends a market's DOT above its fee reserves to any recipient. | Take that excess DOT. Fee reserves backing open orders are excluded (`totalFeeReserveBalance`). |

What the admin **cannot** do: cancel or change other users' orders, move the tokens escrowed for
resting orders, change a market's code (markets are immutable EIP-1167 clones of one
implementation), or stop users from cancelling, reducing or withdrawing, even while halted. It can stall fill claims
by setting `minCrossChainFee` to 0 (see above).

## Pending claims and `adminRedirectClaim`

A pending claim holds a cross-chain settlement that has not been delivered: a fill whose inline XCM
failed, or the escrow a cancelled, reduced or expired cross-chain order returns (see
[how it works](how-it-works.md#pendingclaim-fallback)). Anyone can retry it with `claimSettlement`, and
the order's owner can move it to another parachain with `redirectClaim`, which keeps the beneficiary. Only
`adminRedirectClaim` can change the beneficiary, for a claim that cannot be delivered anywhere else.

The app does not place cross-chain orders yet (#15), but the bootstrap sets a cross-chain fee, so a
direct call to a market can still create pending claims. Once the app trades cross-chain,
`adminRedirectClaim` becomes the main custody risk.

## Custody

- **Test networks:** the admin is the bootstrap's deployer key. On paseo-v2 it is derived from the CI
  deploy mnemonic (see [paseo-v2: one secret](../../apps/trade/docs/deploy.md#paseo-v2-one-secret)); on
  previewnet it is a key the local bootstrap generated, kept in a gitignored state file and replaced by
  a fresh redeploy (see [where the keys are](../../apps/trade/docs/deploy.md#where-the-keys-are)).
- **Before mainnet:** the bootstrap and the deploy workflow are built for demo networks and are not
  production-ready: they leave the admin role with the deploy key, and they may need further security
  hardening. No custody arrangement has been chosen. As part of the first production deployment, hand
  the admin role to an account that never enters CI, such as a multisig (check that a Safe deployment
  is available on Asset Hub).
- **Root governance** through the System precompile is not an option for now: `callerIsRoot` and
  `callerIsOrigin` read the wrong call frame (paritytech/polkadot-sdk#13412), and markets run behind
  delegatecall.
