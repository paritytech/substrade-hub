// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: © 2026 Parity Technologies
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const { readContract } = vi.hoisted(() => ({ readContract: vi.fn() }));
vi.mock("../lib/contract", () => ({ readContract }));
vi.mock("../config/chains", () => ({ activeChain: { name: "testnet" } }));

import { fetchUserOrders, MAX_PAGES, unpackOrderIds } from "./use-user-orders";

const H160 = "0xbbfa164356c66a791c4c5e2596fe5486594c6c68" as const;
const ORIGIN = `0x${"ab".repeat(32)}` as const;
const OTHER_ORIGIN = `0x${"cd".repeat(32)}` as const;
const ACCOUNT = { h160: H160, originAccount: ORIGIN };

let market = 0;
/** A fresh market address per test, so no saved scan state is shared between tests. */
const nextMarket = () => `0x${(++market).toString(16).padStart(40, "0")}` as `0x${string}`;

const pack = (ids: number[]) => ids.reduce((p, id) => (p << 32n) | BigInt(id), 0n);
const range = (from: number, to: number) => Array.from({ length: to - from + 1 }, (_, i) => from + i);

/**
 * A market that lists `listed` for the account. Listed ids are open unless in `closed`, and carry the
 * account's originAccount unless in `foreign`. Returns the `olderThan` of each page read and the ids
 * `getOrder` was called with.
 */
function chain(listed: number[], { closed = [], foreign = [] }: { closed?: number[]; foreign?: number[] } = {}) {
  const pages: number[] = [];
  const reads: number[] = [];
  const newestFirst = [...listed].sort((a, b) => b - a);
  readContract.mockImplementation(async (_abi, fn: string, args: unknown[]) => {
    if (fn === "getOrdersByOwner") {
      const olderThan = Number(args[1]);
      pages.push(olderThan);
      return pack(newestFirst.filter((id) => olderThan === 0 || id < olderThan).slice(0, 8));
    }
    const id = Number(args[0]);
    reads.push(id);
    return {
      owner: H160,
      side: 0,
      status: 0,
      price: 220n * 10n ** 18n,
      remainingAmount: closed.includes(id) ? 0n : 1_000_000n,
      originalAmount: 1_000_000n,
      originAccount: foreign.includes(id) ? OTHER_ORIGIN : ORIGIN,
      expireTimestamp: 0n,
    };
  });
  return { pages, reads };
}

const store = new Map<string, string>();
beforeEach(() => {
  readContract.mockReset();
  store.clear();
  vi.stubGlobal("localStorage", {
    getItem: (k: string) => store.get(k) ?? null,
    setItem: (k: string, v: string) => void store.set(k, v),
  });
});
afterEach(() => vi.unstubAllGlobals());

const sorted = (ids: number[]) => [...ids].sort((a, b) => a - b);

describe("fetchUserOrders", () => {
  it("reads only the ids the market lists for the account", async () => {
    const { pages, reads } = chain([3, 20, 900_000]);
    const { orders, scanningOlder } = await fetchUserOrders(nextMarket(), ACCOUNT);
    expect(pages).toEqual([0]);
    expect(sorted(reads)).toEqual([3, 20, 900_000]);
    expect(orders.map((o) => o.orderId)).toEqual([3, 20, 900_000]);
    expect(scanningOlder).toBe(false);
  });

  it("returns nothing for an account with no listed orders", async () => {
    const { reads } = chain([]);
    const { orders, scanningOlder } = await fetchUserOrders(nextMarket(), ACCOUNT);
    expect(reads).toEqual([]);
    expect(orders).toEqual([]);
    expect(scanningOlder).toBe(false);
  });

  it("follows the list across pages", async () => {
    const { pages, reads } = chain(range(101, 120), { closed: range(101, 118) });
    const { orders, scanningOlder } = await fetchUserOrders(nextMarket(), ACCOUNT);
    expect(pages).toEqual([0, 113, 105]);
    expect(reads).toHaveLength(20);
    expect(orders.map((o) => o.orderId)).toEqual([119, 120]);
    expect(scanningOlder).toBe(false);
  });

  it("reads one more page when the list ends on a full one", async () => {
    const { pages } = chain(range(1, 8));
    const { orders } = await fetchUserOrders(nextMarket(), ACCOUNT);
    expect(pages).toEqual([0, 1]);
    expect(orders).toHaveLength(8);
  });

  it("later reads only the newly listed ids and the account's open orders", async () => {
    const m = nextMarket();
    chain([5, 120], { closed: [5] });
    await fetchUserOrders(m, ACCOUNT);

    const { pages, reads } = chain([5, 120, 302], { closed: [5] });
    const { orders } = await fetchUserOrders(m, ACCOUNT);
    expect(pages).toEqual([0]);
    expect(sorted(reads)).toEqual([120, 302]);
    expect(orders.map((o) => o.orderId)).toEqual([120, 302]);
  });

  it("stops reading an order once it is filled or cancelled", async () => {
    const m = nextMarket();
    chain([7, 9]);
    await fetchUserOrders(m, ACCOUNT);
    chain([7, 9], { closed: [7] });
    expect((await fetchUserOrders(m, ACCOUNT)).orders.map((o) => o.orderId)).toEqual([9]);

    const { reads } = chain([7, 9], { closed: [7] });
    await fetchUserOrders(m, ACCOUNT);
    expect(reads).toEqual([9]);
  });

  it("ignores a listed order placed with another originAccount", async () => {
    chain([4, 6], { foreign: [6] });
    expect((await fetchUserOrders(nextMarket(), ACCOUNT)).orders.map((o) => o.orderId)).toEqual([4]);
  });

  it("reads at most MAX_PAGES pages per fetch and continues on the next one", async () => {
    const m = nextMarket();
    const total = MAX_PAGES * 8 + 20;
    const listed = range(1, total);
    const closed = range(2, total);

    const firstFetch = chain(listed, { closed });
    const a = await fetchUserOrders(m, ACCOUNT);
    expect(firstFetch.pages).toHaveLength(MAX_PAGES);
    expect(firstFetch.reads).toHaveLength(MAX_PAGES * 8);
    expect(a.orders).toEqual([]);
    expect(a.scanningOlder).toBe(true);

    const secondFetch = chain(listed, { closed });
    const b = await fetchUserOrders(m, ACCOUNT);
    expect(secondFetch.pages).toEqual([0, 21, 13, 5]);
    expect(sorted(secondFetch.reads)).toEqual(range(1, 20));
    expect(b.orders.map((o) => o.orderId)).toEqual([1]);
    expect(b.scanningOlder).toBe(false);

    const thirdFetch = chain(listed, { closed });
    await fetchUserOrders(m, ACCOUNT);
    expect(thirdFetch.pages).toEqual([0]);
    expect(thirdFetch.reads).toEqual([1]);
  });

  it("stops a continued part of the list at the ids an earlier fetch already read", async () => {
    const m = nextMarket();
    const key = `substrade:open-orders:testnet:${m}:${H160}:${ORIGIN}`.toLowerCase();
    store.set(key, JSON.stringify({ newest: 50, tracked: [], pending: [[40, 30]] }));
    const { pages, reads } = chain(range(25, 50), { closed: range(25, 50) });
    await fetchUserOrders(m, ACCOUNT);
    expect(pages).toEqual([0, 40, 32]);
    expect(sorted(reads)).toEqual(range(31, 39));
    expect(JSON.parse(store.get(key)!)).toEqual({ newest: 50, tracked: [], pending: [] });
  });

  it("resumes from the saved state after a reload", async () => {
    const m = nextMarket();
    const key = `substrade:open-orders:testnet:${m}:${H160}:${ORIGIN}`.toLowerCase();
    store.set(key, JSON.stringify({ newest: 80, tracked: [12], pending: [] }));
    const { reads } = chain([12, 80, 82]);
    const { orders } = await fetchUserOrders(m, ACCOUNT);
    expect(sorted(reads)).toEqual([12, 82]);
    expect(orders.map((o) => o.orderId)).toEqual([12, 82]);
    expect(JSON.parse(store.get(key)!)).toEqual({ newest: 82, tracked: [12, 82], pending: [] });
  });

  it("starts over from a state saved in an older format", async () => {
    const m = nextMarket();
    const key = `substrade:open-orders:testnet:${m}:${H160}:${ORIGIN}`.toLowerCase();
    store.set(key, JSON.stringify({ lastScannedId: 80, tracked: [12], unread: [] }));
    const { reads } = chain([12, 40]);
    const { orders } = await fetchUserOrders(m, ACCOUNT);
    expect(sorted(reads)).toEqual([12, 40]);
    expect(orders.map((o) => o.orderId)).toEqual([12, 40]);
  });

  it("starts over when the newest listed id is older than the one seen (a reset)", async () => {
    const m = nextMarket();
    chain([350]);
    await fetchUserOrders(m, ACCOUNT);

    const { reads } = chain([2]);
    const { orders } = await fetchUserOrders(m, ACCOUNT);
    expect(reads).toEqual([2]);
    expect(orders.map((o) => o.orderId)).toEqual([2]);
  });

  it("fails without marking ids read when a read fails, so the next poll reads them", async () => {
    const m = nextMarket();
    chain([15]);
    readContract.mockImplementationOnce(async () => pack([15])).mockRejectedValueOnce(new Error("rpc down"));
    await expect(fetchUserOrders(m, ACCOUNT)).rejects.toThrow("rpc down");

    const { reads } = chain([15]);
    expect((await fetchUserOrders(m, ACCOUNT)).orders.map((o) => o.orderId)).toEqual([15]);
    expect(reads).toEqual([15]);
  });

  it("works without storage", async () => {
    vi.stubGlobal("localStorage", {
      getItem: () => {
        throw new Error("blocked");
      },
      setItem: () => {
        throw new Error("blocked");
      },
    });
    const m = nextMarket();
    chain([1]);
    await fetchUserOrders(m, ACCOUNT);
    const { reads } = chain([1, 6]);
    expect((await fetchUserOrders(m, ACCOUNT)).orders.map((o) => o.orderId)).toEqual([1, 6]);
    expect(sorted(reads)).toEqual([1, 6]);
  });
});

describe("unpackOrderIds", () => {
  it("returns the ids newest first", () => {
    expect(unpackOrderIds(pack([39, 38, 7]))).toEqual([39, 38, 7]);
  });

  it("returns a full page of the largest ids", () => {
    const ids = range(0xffff_fff8, 0xffff_ffff).reverse();
    expect(unpackOrderIds(pack(ids))).toEqual(ids);
  });

  it("returns nothing for an empty page", () => {
    expect(unpackOrderIds(0n)).toEqual([]);
  });
});
