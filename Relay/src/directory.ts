import { DurableObject } from "cloudflare:workers";
import { sha256Hex } from "./crypto";
import type { Env } from "./env";
import { isUsable, signProviderToken, type ProviderToken } from "./push";

// One instance, named "directory": live pairing codes, rate limits and the
// relay's one signed token for Apple's push service. Codes
// are stored as SHA-256 hashes and consumed by the first claim. A rate-limit
// count is keyed by IP address, so it's deleted as soon as its window ends:
// the alarm always wakes for the next code or count due to go (privacy
// policy, 16 November 2026).

interface CodeEntry {
  pairingID: string;
  expiresAt: number;
}

/** A rate-limit count. Before 16 November 2026 counts were bare numbers. */
interface RateEntry {
  count: number;
  /** When the window ends and the count is deleted. */
  until: number;
}

/** How long a bare-number count from before 16 November 2026 is kept: the longest window. */
const LEGACY_RATE_KEEP_MS = 60 * 60 * 1000;

export const CODE_TTL_MS = 5 * 60 * 1000;
/** Wrong codes one address may send inside a code's lifetime. */
export const MAX_FAILED_CLAIMS = 5;

export class Directory extends DurableObject<Env> {
  /** Replaces the pairing's previous code. Returns the expiry. */
  async registerCode(pairingID: string, code: string, now = Date.now()): Promise<number> {
    const previous = await this.ctx.storage.get<string>(`pairing:${pairingID}`);
    if (previous) await this.ctx.storage.delete(`code:${previous}`);
    const hash = await sha256Hex(code);
    const expiresAt = now + CODE_TTL_MS;
    await this.ctx.storage.put({ [`code:${hash}`]: { pairingID, expiresAt } satisfies CodeEntry, [`pairing:${pairingID}`]: hash });
    await this.scheduleCleanup(expiresAt);
    return expiresAt;
  }

  /**
   * One-time: the code is gone after this, whether or not it was valid.
   *
   * A wrong code counts against the address that sent it, and nobody else.
   * Until 23 December 2026 five wrong codes from anyone, in five minutes,
   * cleared every live code: a few people mistyping could stop everyone
   * pairing. A right guess still gives nothing by itself, as the person at
   * the Mac has to allow the device.
   */
  async consumeCode(code: string, address: string, now = Date.now()): Promise<{ pairingID: string } | { wait: number } | null> {
    const hash = await sha256Hex(code);
    const wrong = `wrong:${address}`;
    const wait = await this.isOver(wrong, MAX_FAILED_CLAIMS, CODE_TTL_MS, now);
    if (wait) return { wait };
    const entry = await this.ctx.storage.get<CodeEntry>(`code:${hash}`);
    if (entry) {
      await this.ctx.storage.delete([`code:${hash}`, `pairing:${entry.pairingID}`]);
      if (entry.expiresAt > now) return { pairingID: entry.pairingID };
      return null;
    }
    await this.hit(wrong, MAX_FAILED_CLAIMS, CODE_TTL_MS / 1000, now);
    return null;
  }

  async removeCodeFor(pairingID: string): Promise<void> {
    const previous = await this.ctx.storage.get<string>(`pairing:${pairingID}`);
    if (previous) await this.ctx.storage.delete([`code:${previous}`, `pairing:${pairingID}`]);
  }

  private signing?: Promise<ProviderToken>;

  /** The token every pairing signs its pushes with; see ProviderTokenStore. Undefined without a key. */
  async pushToken(): Promise<ProviderToken | undefined> {
    const { APNS_KEY_P8: keyP8, APNS_KEY_ID: keyID, APNS_TEAM_ID: teamID } = this.env;
    if (!keyP8 || !keyID || !teamID) return undefined;
    const held = await this.ctx.storage.get<ProviderToken>("apns");
    if (isUsable(held, { keyID, teamID })) return held;
    // Every pairing's runs out at the same moment: the first to ask has it signed.
    return (this.signing ??= signProviderToken({ keyP8, keyID, teamID })
      .then(async (made) => {
        await this.ctx.storage.put("apns", made);
        return made;
      })
      .finally(() => (this.signing = undefined)));
  }

  /**
   * Fixed-window counter. Returns 0 when allowed, or the seconds to wait.
   */
  async hit(key: string, limit: number, windowSeconds: number, now = Date.now()): Promise<number> {
    const windowMs = windowSeconds * 1000;
    const start = Math.floor(now / windowMs) * windowMs;
    const until = start + windowMs;
    const storageKey = `rate:${key}:${start}`;
    const count = rateCount(await this.ctx.storage.get<RateEntry | number>(storageKey)) + 1;
    await this.ctx.storage.put(storageKey, { count, until } satisfies RateEntry);
    if (count === 1) await this.scheduleCleanup(until);
    return count > limit ? Math.ceil((until - now) / 1000) : 0;
  }

  /** The seconds to wait when the count has already reached its limit, or 0. Counts nothing. */
  private async isOver(key: string, limit: number, windowMs: number, now: number): Promise<number> {
    const start = Math.floor(now / windowMs) * windowMs;
    const count = rateCount(await this.ctx.storage.get<RateEntry | number>(`rate:${key}:${start}`));
    return count >= limit ? Math.ceil((start + windowMs - now) / 1000) : 0;
  }

  private async scheduleCleanup(at: number): Promise<void> {
    const current = await this.ctx.storage.getAlarm();
    if (current === null || current > at) await this.ctx.storage.setAlarm(at + 1000);
  }

  /** Deletes every count and code whose time is up, then wakes again for the next. */
  async alarm(): Promise<void> {
    const now = Date.now();
    // "failures" held the times of wrong codes until 23 December 2026.
    const stale: string[] = ["failures"];
    const later: number[] = [];
    for (const [key, value] of await this.ctx.storage.list<RateEntry | number>({ prefix: "rate:" })) {
      // An IPv6 address has colons of its own: the window's start is the last field.
      const until = typeof value === "number" ? Number(key.split(":").pop()) + LEGACY_RATE_KEEP_MS : value.until;
      if (until <= now) stale.push(key);
      else later.push(until);
    }
    for (const [key, value] of await this.ctx.storage.list<CodeEntry>({ prefix: "code:" })) {
      if (value.expiresAt <= now) stale.push(key, `pairing:${value.pairingID}`);
      else later.push(value.expiresAt);
    }
    // Storage deletes at most 128 keys at a time.
    for (let i = 0; i < stale.length; i += 128) await this.ctx.storage.delete(stale.slice(i, i + 128));
    if (later.length) await this.ctx.storage.setAlarm(Math.min(...later) + 1000);
  }
}

function rateCount(entry: RateEntry | number | undefined): number {
  if (entry === undefined) return 0;
  return typeof entry === "number" ? entry : entry.count;
}
