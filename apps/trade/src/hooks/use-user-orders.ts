// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: © 2026 Parity Technologies
import { useQuery } from "@tanstack/react-query";
import { readContract } from "../lib/contract";
import { dlobAbi } from "../abi/dlob";
import { useMarketStore } from "../stores/market";
import { useWalletStore } from "../stores/wallet";
import { POLL_INTERVAL_MS } from "../config/constants";
import { activeChain } from "../config/chains";
import { isOpenOrder } from "../lib/orders";
import { type Order } from "../types/order";
import { Side } from "../types/market";

// Order struct from contract: (owner, side, status, price, remainingAmount, originalAmount, originAccount, expireTimestamp)
type RawOrder = {
  owner: `0x${string}`;
  side: number;
  status: number;
  price: bigint;
  remainingAmount: bigint;
  originalAmount: bigint;
  originAccount: `0x${string}`;
  expireTimestamp: bigint;
};

/** Ids in one `getOrdersByOwner` page. */
const PAGE_SIZE = 8;
/** Most `getOrdersByOwner` pages read per fetch. Listed ids a fetch does not reach are read by later ones. */
export const MAX_PAGES = 25;
/** Order reads sent at once. */
const READ_BATCH = 50;

/**
 * What a fetch carries over to the next one, per network, market and account. The market lists the
 * orders of an account that rested on the book, newest first; the list only grows, and a filled or
 * cancelled order never reopens, so each listed id is read once and only the account's open orders are
 * read again.
 */
interface ScanState {
  /** Newest listed id seen. */
  newest: number;
  /** The account's orders that were open when last read. */
  tracked: number[];
  /**
   * Parts of the list not read yet, as `[olderThan, stop]`: the ids listed below `olderThan`, down to
   * the first one at or below `stop`.
   */
  pending: Array<[number, number]>;
}

export interface UserOrders {
  orders: Order[];
  /** Part of the list remains unread, so an older open order of the account may still be missing. */
  scanningOlder: boolean;
}

const freshState = (): ScanState => ({ newest: 0, tracked: [], pending: [] });

const isSegment = (r: unknown): r is [number, number] =>
  Array.isArray(r) && r.length === 2 && r.every(Number.isInteger);

/** The ids of a `getOrdersByOwner` page, newest first: 32 bits each, the last one in the lowest bits. */
export function unpackOrderIds(packed: bigint): number[] {
  const ids: number[] = [];
  for (let p = packed; p !== 0n; p >>= 32n) ids.unshift(Number(p & 0xffffffffn));
  return ids;
}

const memoryStates = new Map<string, ScanState>();

function loadState(key: string): ScanState | null {
  try {
    const raw = localStorage.getItem(key);
    if (raw) {
      const s = JSON.parse(raw) as Partial<ScanState>;
      if (
        Number.isInteger(s.newest) &&
        Array.isArray(s.tracked) &&
        s.tracked.every(Number.isInteger) &&
        Array.isArray(s.pending) &&
        s.pending.every(isSegment)
      ) {
        return s as ScanState;
      }
    }
  } catch {
    /* storage unavailable or corrupt: use the in-memory state */
  }
  return memoryStates.get(key) ?? null;
}

function saveState(key: string, state: ScanState): void {
  memoryStates.set(key, state);
  try {
    localStorage.setItem(key, JSON.stringify(state));
  } catch {
    /* storage unavailable: the in-memory state lasts until reload */
  }
}

function toOrder(orderId: number, raw: RawOrder): Order {
  return {
    orderId,
    side: raw.side as Side,
    price: raw.price,
    amount: raw.remainingAmount,
    filled: raw.originalAmount - raw.remainingAmount,
    originAccount: raw.originAccount,
    settlementAccount: "0x" as `0x${string}`, // not in Order struct
    destParaId: 0,
    expireTimestamp: raw.expireTimestamp,
    isActive: true,
  };
}

/**
 * The account's open orders. Reads the ids the market lists for the account since the previous fetch,
 * continues any part of the list an earlier fetch left unread (at most `MAX_PAGES` pages in all), and
 * reads the account's orders that were still open. The cost follows the account's own orders, whatever
 * other accounts place.
 */
export async function fetchUserOrders(
  marketAddr: `0x${string}`,
  account: { h160: `0x${string}`; originAccount: `0x${string}` },
): Promise<UserOrders> {
  const key = `substrade:open-orders:${activeChain.name}:${marketAddr}:${account.h160}:${account.originAccount}`.toLowerCase();
  const page = async (olderThan: number) =>
    unpackOrderIds((await readContract(dlobAbi, "getOrdersByOwner", [account.h160, olderThan], marketAddr)) as bigint);

  let state = loadState(key) ?? freshState();
  const first = await page(0);
  const top = first[0] ?? 0;
  // An older newest id than already seen: the market was reset, so the saved ids describe other orders.
  if (top < state.newest) state = freshState();

  // A failed read fails the fetch, so no id is marked read without being read; the next poll retries.
  const found: number[] = [];
  const pending: Array<[number, number]> = [];
  let pages = 1;
  let ids: number[] | null = first;
  for (const [from, stop] of [[0, state.newest] as [number, number], ...state.pending]) {
    let olderThan = from;
    for (;;) {
      if (!ids) {
        if (pages >= MAX_PAGES) {
          pending.push([olderThan, stop]);
          break;
        }
        ids = await page(olderThan);
        pages++;
      }
      const fresh = ids.filter((id) => id > stop);
      found.push(...fresh);
      const done = fresh.length < PAGE_SIZE;
      olderThan = ids[ids.length - 1] ?? olderThan;
      ids = null;
      if (done) break;
    }
  }

  const toRead = [...new Set([...state.tracked, ...found])];
  const raws: RawOrder[] = [];
  for (let i = 0; i < toRead.length; i += READ_BATCH) {
    const batch = toRead.slice(i, i + READ_BATCH);
    raws.push(
      ...((await Promise.all(
        batch.map((id) => readContract(dlobAbi, "getOrder", [id], marketAddr)),
      )) as RawOrder[]),
    );
  }

  const orders: Order[] = [];
  toRead.forEach((id, i) => {
    // Open = Active AND not fully filled (the DLOB doesn't flip status to Filled on a full fill).
    if (isOpenOrder(raws[i]!, account)) orders.push(toOrder(id, raws[i]!));
  });
  orders.sort((a, b) => a.orderId - b.orderId);

  saveState(key, { newest: Math.max(top, state.newest), tracked: orders.map((o) => o.orderId), pending });
  return { orders, scanningOlder: pending.length > 0 };
}

export function useUserOrders() {
  const market = useMarketStore((s) => s.selectedMarket);
  const h160 = useWalletStore((s) => s.h160);
  const originAccount = useWalletStore((s) => s.originAccount);

  return useQuery({
    queryKey: ["userOrders", market?.address, h160, originAccount],
    queryFn: () => fetchUserOrders(market!.address, { h160: h160!, originAccount: originAccount! }),
    enabled: !!market && !!h160 && !!originAccount,
    refetchInterval: POLL_INTERVAL_MS * 2,
  });
}
