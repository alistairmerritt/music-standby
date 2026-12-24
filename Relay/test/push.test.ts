import { runInDurableObject } from "cloudflare:test";
import { directoryStub } from "./helpers";
import { afterEach, describe, expect, it } from "vitest";
import { APNsPushSender, makeActivityEnd, makeActivityStart, makeActivityUpdate, makeHandBackAlert, makeHandBackWake, makePush, makeReminder, tokenIsDead, type APNsEnvironment, type EnvironmentStore, type ProviderToken, type ProviderTokenStore } from "../src/push";
import type { NowPlayingAttributes } from "../src/protocol";

const attributes: NowPlayingAttributes = {
  id: "9d0f3c2a-6b1e-4f7d-8a5c-2e4b6d8f0a1c",
  macName: "Studio Mac",
  revision: 1794207600001,
  isPlaying: true,
  elapsedTime: 251.5,
  timestamp: "2026-11-09T07:00:00.250Z",
  track: { id: "pid:542CEB17C137B39E", title: "Glasshouse Avenue", artist: "The Marram Grass", album: "The Marram Grass", duration: 473.114, artworkID: "" },
  canGoNext: true,
  canGoPrevious: true,
};

async function testKey() {
  const pair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const pkcs8 = new Uint8Array((await crypto.subtle.exportKey("pkcs8", pair.privateKey)) as ArrayBuffer);
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...pkcs8))}\n-----END PRIVATE KEY-----`;
  return { pem, publicKey: pair.publicKey };
}

function b64urlDecode(s: string): Uint8Array {
  const b64 = s.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((s.length + 3) % 4);
  return Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
}

describe("APNs push payloads", () => {
  it("builds start and update with full attributes and end with only the id", () => {
    const start = makePush("start", "aa", attributes, 1794207600999);
    expect(start.payload).toEqual({ aps: { event: "start", timestamp: 1794207600, attributes } });
    const end = makePush("end", "aa", attributes);
    expect(end.payload.aps.attributes).toEqual({ id: attributes.id });
  });

  it("recognises tokens APNs will never accept again", () => {
    expect(tokenIsDead({ status: 410, reason: "Unregistered" })).toBe(true);
    expect(tokenIsDead({ status: 400, reason: "BadDeviceToken" })).toBe(true);
    expect(tokenIsDead({ status: 400, reason: "BadTopic" })).toBe(false);
    expect(tokenIsDead({ status: 429, reason: "TooManyRequests" })).toBe(false);
    expect(tokenIsDead({ status: 200 })).toBe(false);
  });
});

describe("APNsPushSender", () => {
  it("signs an ES256 provider token that verifies with the key's public half", async () => {
    const { pem, publicKey } = await testKey();
    const sender = new APNsPushSender({ keyP8: pem, keyID: "ABC123DEFG", teamID: "TEAM123456", topic: "t", environment: "development" });
    const jwt = await sender.providerToken(1794207600000);
    const [header, claims, signature] = jwt.split(".");
    expect(JSON.parse(new TextDecoder().decode(b64urlDecode(header)))).toEqual({ alg: "ES256", kid: "ABC123DEFG" });
    expect(JSON.parse(new TextDecoder().decode(b64urlDecode(claims)))).toEqual({ iss: "TEAM123456", iat: 1794207600 });
    const valid = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, publicKey, b64urlDecode(signature), new TextEncoder().encode(`${header}.${claims}`));
    expect(valid).toBe(true);
    // Reused inside 30 minutes, renewed after.
    expect(await sender.providerToken(1794207600000 + 29 * 60_000)).toBe(jwt);
    expect(await sender.providerToken(1794207600000 + 31 * 60_000)).not.toBe(jwt);
  });

  it("sends Apple's nowplaying headers and body to the token's device path", async () => {
    const { pem } = await testKey();
    const seen: Request[] = [];
    const fetcher = (async (input: RequestInfo | URL, init?: RequestInit) => {
      seen.push(new Request(input, init));
      return new Response(null, { status: 200 });
    }) as typeof fetch;
    const sender = new APNsPushSender(
      { keyP8: pem, keyID: "K", teamID: "T", topic: "com.alistairmerritt.MusicStandBy.push-type.nowplaying", environment: "development" },
      fetcher,
    );
    const push = makePush("update", "0123abcd", attributes);
    expect(await sender.send(push)).toEqual({ status: 200 });
    const request = seen[0];
    expect(request.url).toBe("https://api.sandbox.push.apple.com/3/device/0123abcd");
    expect(request.method).toBe("POST");
    expect(request.headers.get("apns-push-type")).toBe("nowplaying");
    expect(request.headers.get("apns-topic")).toBe("com.alistairmerritt.MusicStandBy.push-type.nowplaying");
    expect(request.headers.get("apns-priority")).toBe("10");
    expect(request.headers.get("authorization")).toMatch(/^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
    expect(Number(request.headers.get("apns-expiration"))).toBeGreaterThan(Date.now() / 1000);
    expect(await request.json()).toEqual(push.payload);
  });

  it("reports APNs' reason on failure and uses the production host when told", async () => {
    const { pem } = await testKey();
    const fetcher = (async () => new Response(JSON.stringify({ reason: "BadDeviceToken" }), { status: 400 })) as typeof fetch;
    const sender = new APNsPushSender({ keyP8: pem, keyID: "K", teamID: "T", topic: "t", environment: "production" }, fetcher);
    expect(sender.host).toBe("https://api.push.apple.com");
    expect(await sender.send(makePush("end", "ff", attributes))).toEqual({ status: 400, reason: "BadDeviceToken" });
  });

  it("sends a reminder as a silent alert to the app's own topic, replacing the last", async () => {
    const { pem } = await testKey();
    const seen: Request[] = [];
    const fetcher = (async (input: RequestInfo | URL, init?: RequestInit) => {
      seen.push(new Request(input, init));
      return new Response(null, { status: 200 });
    }) as typeof fetch;
    const sender = new APNsPushSender(
      { keyP8: pem, keyID: "K", teamID: "T", topic: "com.alistairmerritt.MusicStandBy.push-type.nowplaying", environment: "development" },
      fetcher,
    );
    const reminder = makeReminder("0123abcd", "Studio Mac");
    expect(await sender.sendAlert(reminder)).toEqual({ status: 200 });
    const request = seen[0];
    expect(request.url).toBe("https://api.sandbox.push.apple.com/3/device/0123abcd");
    expect(request.headers.get("apns-push-type")).toBe("alert");
    expect(request.headers.get("apns-topic")).toBe("com.alistairmerritt.MusicStandBy");
    expect(request.headers.get("apns-collapse-id")).toBe("mac-playing");
    expect(Number(request.headers.get("apns-expiration"))).toBeGreaterThan(Date.now() / 1000 + 60);
    const body = (await request.json()) as any;
    expect(body.aps.alert).toEqual({ title: "Music playing on Studio Mac", body: "Tap to show it on your Lock Screen and in StandBy." });
    expect(body.aps.sound).toBeUndefined();
    expect(body.aps["interruption-level"]).toBe("time-sensitive");
  });

  it("wakes the app for Continue from iPhone with a priority-5 background push, and its fallback expires sooner", async () => {
    const { pem } = await testKey();
    const seen: Request[] = [];
    const fetcher = (async (input: RequestInfo | URL, init?: RequestInit) => {
      seen.push(new Request(input, init));
      return new Response(null, { status: 200 });
    }) as typeof fetch;
    const sender = new APNsPushSender(
      { keyP8: pem, keyID: "K", teamID: "T", topic: "com.alistairmerritt.MusicStandBy.push-type.nowplaying", environment: "production" },
      fetcher,
    );
    const request = { requestID: "3E7A1C5B-9D2F-4A68-B0C4-6E8F1A3B5D7C", expiresAt: "2026-11-12T10:02:00.000Z" };
    expect(await sender.sendBackground(makeHandBackWake("0123abcd", request))).toEqual({ status: 200 });
    const wake = seen[0];
    expect(wake.url).toBe("https://api.push.apple.com/3/device/0123abcd");
    expect(wake.headers.get("apns-push-type")).toBe("background");
    expect(wake.headers.get("apns-priority")).toBe("5");
    expect(wake.headers.get("apns-topic")).toBe("com.alistairmerritt.MusicStandBy");
    expect(wake.headers.get("apns-collapse-id")).toBeNull();
    expect(await wake.json()).toEqual({ aps: { "content-available": 1 }, handBack: request });

    await sender.sendAlert(makeHandBackAlert("0123abcd", "Studio Mac", request));
    const alert = seen[1];
    expect(alert.headers.get("apns-push-type")).toBe("alert");
    expect(alert.headers.get("apns-collapse-id")).toBe("hand-back");
    expect(Number(alert.headers.get("apns-expiration"))).toBeLessThanOrEqual(Date.now() / 1000 + 2 * 60 + 1);
    expect(((await alert.json()) as any).handBack).toEqual(request);
  });

  describe("the APNs environment", () => {
    function apns(answers: Record<string, () => Response>) {
      const seen: string[] = [];
      const fetcher = (async (input: RequestInfo | URL) => {
        const url = new Request(input).url;
        seen.push(new URL(url).host);
        return (answers[new URL(url).host] ?? (() => new Response(null, { status: 200 })))();
      }) as typeof fetch;
      return { seen, fetcher };
    }
    const badToken = () => new Response(JSON.stringify({ reason: "BadDeviceToken" }), { status: 400 });
    function memoryEnvironments(): EnvironmentStore & { saved?: APNsEnvironment } {
      const store = {
        saved: undefined as APNsEnvironment | undefined,
        get: async () => store.saved,
        put: async (environment: APNsEnvironment) => {
          store.saved = environment;
        },
      };
      return store;
    }

    it("follows a TestFlight build's token to production, and stays there", async () => {
      const { pem } = await testKey();
      const { seen, fetcher } = apns({ "api.sandbox.push.apple.com": badToken });
      const environments = memoryEnvironments();
      const config = { keyP8: pem, keyID: "K", teamID: "T", topic: "t", environment: "development" as const };
      const sender = new APNsPushSender(config, fetcher, undefined, environments);
      expect(await sender.send(makePush("update", "ab", attributes))).toEqual({ status: 200 });
      expect(seen).toEqual(["api.sandbox.push.apple.com", "api.push.apple.com"]);
      expect(environments.saved).toBe("production");
      // The next push, and a reminder, go straight to production.
      expect(await sender.sendAlert(makeReminder("cd", "Studio Mac"))).toEqual({ status: 200 });
      expect(seen.slice(2)).toEqual(["api.push.apple.com"]);
      // So does a sender made after the Durable Object woke up again.
      const woken = new APNsPushSender(config, fetcher, undefined, environments);
      await woken.send(makePush("update", "ab", attributes));
      expect(seen.slice(3)).toEqual(["api.push.apple.com"]);
    });

    it("follows a development build back to the sandbox", async () => {
      const { pem } = await testKey();
      const { seen, fetcher } = apns({ "api.push.apple.com": badToken });
      const environments = memoryEnvironments();
      environments.saved = "production";
      const sender = new APNsPushSender({ keyP8: pem, keyID: "K", teamID: "T", topic: "t", environment: "development" }, fetcher, undefined, environments);
      expect(await sender.send(makePush("start", "ab", attributes))).toEqual({ status: 200 });
      expect(seen).toEqual(["api.push.apple.com", "api.sandbox.push.apple.com"]);
      expect(environments.saved).toBe("development");
    });

    it("reports a token both environments refuse as dead, and learns nothing", async () => {
      const { pem } = await testKey();
      const { seen, fetcher } = apns({ "api.sandbox.push.apple.com": badToken, "api.push.apple.com": badToken });
      const environments = memoryEnvironments();
      const sender = new APNsPushSender({ keyP8: pem, keyID: "K", teamID: "T", topic: "t", environment: "development" }, fetcher, undefined, environments);
      const result = await sender.send(makePush("update", "ab", attributes));
      expect(result).toEqual({ status: 400, reason: "BadDeviceToken" });
      expect(tokenIsDead(result)).toBe(true);
      expect(seen).toHaveLength(2);
      expect(environments.saved).toBeUndefined();
    });

    it("tries the other environment only for BadDeviceToken", async () => {
      const { pem } = await testKey();
      for (const [status, reason] of [[410, "Unregistered"], [400, "DeviceTokenNotForTopic"], [429, "TooManyRequests"], [500, "InternalServerError"]] as const) {
        const { seen, fetcher } = apns({ "api.sandbox.push.apple.com": () => new Response(JSON.stringify({ reason }), { status }) });
        const sender = new APNsPushSender({ keyP8: pem, keyID: "K", teamID: "T", topic: "t", environment: "development" }, fetcher, undefined, memoryEnvironments());
        expect(await sender.send(makePush("update", "ab", attributes))).toEqual({ status, reason });
        expect([...new Set(seen)]).toEqual(["api.sandbox.push.apple.com"]);
      }
    });
  });

  describe("the global fetch", () => {
    const realFetch = globalThis.fetch;
    afterEach(() => {
      globalThis.fetch = realFetch;
    });

    it("is called without a this, as Workers require", async () => {
      // A deployed Worker throws "Illegal invocation" when fetch is called as a
      // method of another object; this stand-in does the same.
      const { pem } = await testKey();
      let calls = 0;
      globalThis.fetch = function (this: unknown) {
        if (this !== undefined && this !== globalThis) throw new TypeError("Illegal invocation");
        calls += 1;
        return Promise.resolve(new Response(null, { status: 200 }));
      } as typeof fetch;
      const sender = new APNsPushSender({ keyP8: pem, keyID: "K", teamID: "T", topic: "t", environment: "development" });
      expect(await sender.send(makePush("update", "ab", attributes))).toEqual({ status: 200 });
      expect(calls).toBe(1);
    });
  });

  describe("the provider token", () => {
    const t0 = 1794207600000;
    function memoryStore(): ProviderTokenStore & { saved?: ProviderToken; puts: number } {
      const store = {
        saved: undefined as ProviderToken | undefined,
        puts: 0,
        get: async () => store.saved,
        put: async (token: ProviderToken | undefined) => {
          store.saved = token;
          store.puts += 1;
        },
      };
      return store;
    }

    it("outlives the sender, so a woken Durable Object doesn't sign a new one", async () => {
      const { pem } = await testKey();
      const config = { keyP8: pem, keyID: "K", teamID: "T", topic: "t", environment: "development" as const };
      const store = memoryStore();
      const jwt = await new APNsPushSender(config, undefined, store).providerToken(t0);
      expect(store.saved).toEqual({ token: jwt, issuedAt: t0, keyID: "K", teamID: "T" });
      expect(await new APNsPushSender(config, undefined, store).providerToken(t0 + 25 * 60_000)).toBe(jwt);
      expect(store.puts).toBe(1);
      // Past 30 minutes a new one is signed and stored.
      const renewed = await new APNsPushSender(config, undefined, store).providerToken(t0 + 31 * 60_000);
      expect(renewed).not.toBe(jwt);
      expect(store.saved?.token).toBe(renewed);
    });

    // Two Macs, each signing its own, lost pushes on 23 December 2026.
    it("is one for the whole relay: the directory signs it once, however many ask at once", async () => {
      const { pem } = await testKey();
      const tokens: any = await (runInDurableObject as any)(directoryStub(), async (instance: any, state: DurableObjectState) => {
        const real = instance.env;
        instance.env = { ...real, APNS_KEY_P8: pem, APNS_KEY_ID: "MAIN", APNS_TEAM_ID: "T" };
        const first = await Promise.all(Array.from({ length: 20 }, () => instance.pushToken()));
        const again = await instance.pushToken();
        // Due: one new one, for all of them.
        await state.storage.put("apns", { ...again, issuedAt: Date.now() - 31 * 60_000 });
        const next = await Promise.all(Array.from({ length: 20 }, () => instance.pushToken()));
        instance.env = { ...real, APNS_KEY_P8: undefined };
        const none = await instance.pushToken();
        instance.env = real;
        await state.storage.delete("apns");
        return { first, again, next, none };
      });
      expect(new Set([...tokens.first, tokens.again].map((t) => t.token)).size).toBe(1);
      expect(new Set(tokens.next.map((t: any) => t.token)).size).toBe(1);
      expect(tokens.next[0].token).not.toBe(tokens.first[0].token);
      expect(tokens.none).toBeUndefined();
    });

    it("a push APNs was too busy for goes once more; one it refused doesn't", async () => {
      const { pem } = await testKey();
      const send = async (answers: [number, string?][]) => {
        let sent = 0;
        const fetcher = (async () => {
          const [status, reason] = answers[Math.min(sent++, answers.length - 1)];
          return new Response(status === 200 ? null : JSON.stringify({ reason }), { status });
        }) as typeof fetch;
        const sender = new APNsPushSender({ keyP8: pem, keyID: "K", teamID: "T", topic: "t", environment: "development" }, fetcher);
        return [(await sender.send(makePush("update", "ab", attributes))).status, sent];
      };
      const all = await Promise.all([
        send([[429, "TooManyProviderTokenUpdates"], [200]]), send([[503, "ServiceUnavailable"], [200]]), send([[500, "InternalServerError"]]),
        send([[429, "TooManyRequests"], [200]]), send([[410, "Unregistered"], [200]]),
      ]);
      expect(all).toEqual([[200, 2], [200, 2], [500, 2], [429, 1], [410, 1]]);
    });

    it("isn't reused for a different key or team", async () => {
      const { pem } = await testKey();
      const store = memoryStore();
      const jwt = await new APNsPushSender({ keyP8: pem, keyID: "K", teamID: "T", topic: "t", environment: "development" }, undefined, store).providerToken(t0);
      const otherKey = await new APNsPushSender({ keyP8: pem, keyID: "K2", teamID: "T", topic: "t", environment: "development" }, undefined, store).providerToken(t0 + 60_000);
      expect(otherKey).not.toBe(jwt);
      const otherTeam = await new APNsPushSender({ keyP8: pem, keyID: "K2", teamID: "T2", topic: "t", environment: "development" }, undefined, store).providerToken(t0 + 120_000);
      expect(otherTeam).not.toBe(otherKey);
    });

    it("is dropped when APNs says it expired", async () => {
      const { pem } = await testKey();
      const store = memoryStore();
      const seen: string[] = [];
      let answer = new Response(JSON.stringify({ reason: "ExpiredProviderToken" }), { status: 403 });
      const fetcher = (async (input: RequestInfo | URL, init?: RequestInit) => {
        seen.push(new Request(input, init).headers.get("authorization") ?? "");
        return answer;
      }) as typeof fetch;
      const sender = new APNsPushSender({ keyP8: pem, keyID: "K", teamID: "T", topic: "t", environment: "development" }, fetcher, store);
      expect(await sender.send(makePush("update", "ab", attributes))).toEqual({ status: 403, reason: "ExpiredProviderToken" });
      expect(store.saved).toBeUndefined();
      answer = new Response(null, { status: 200 });
      expect(await sender.send(makePush("update", "ab", attributes))).toEqual({ status: 200 });
      expect(seen[1]).not.toBe(seen[0]);
      expect(store.saved?.token).toBe(seen[1].replace("bearer ", ""));
    });
  });
});

describe("Live Activity pushes (experiment)", () => {
  const content = { title: "Low Sun", artist: "Drift Hotel", album: "Breakwater", artworkID: "", isPlaying: true, elapsed: 3, capturedAt: 1_794_000_000, duration: 214, canGoNext: true };
  const sender = new APNsPushSender({ keyP8: "", keyID: "K", teamID: "T", topic: "com.example.App.push-type.nowplaying", environment: "development" });

  it("uses the liveactivity push type on the app's liveactivity topic, at the push's priority", () => {
    const update = makeActivityUpdate("aa", "id", content, 5, 1_794_000_000_000);
    const headers = sender.activityHeaders(update, "jwt");
    expect(headers["apns-push-type"]).toBe("liveactivity");
    expect(headers["apns-topic"]).toBe("com.example.App.push-type.liveactivity");
    expect(headers["apns-priority"]).toBe("5");
    expect(sender.activityHeaders(makeActivityStart("aa", { activityID: "id", macName: "Mac" }, content), "jwt")["apns-priority"]).toBe("10");
  });

  it("gives an update a stale date, and an end an immediate dismissal", () => {
    const update = makeActivityUpdate("aa", "id", content, 10, 1_794_000_000_000);
    expect(update.payload.aps).toEqual({ event: "update", timestamp: 1_794_000_000, "content-state": content, "stale-date": 1_794_000_000 + 1800 });
    const end = makeActivityEnd("aa", "id", content, 1_794_000_000_000);
    expect(end.payload.aps["dismissal-date"]).toBe(1_794_000_000);
    expect(end.payload.aps.alert).toBeUndefined();
  });
});

// Apple: "Sending channel management requests to APNs" and "Sending broadcast
// push notification requests to APNs" (10 December 2026; see ActivityChannel).
describe("Live Activity channels", () => {
  const content = { title: "Low Sun", artist: "Drift Hotel", album: "Breakwater", artworkID: "", isPlaying: true, elapsed: 3, capturedAt: 1_794_000_000, duration: 214, canGoNext: true };
  type Seen = { url: string; method: string; headers: Headers; body: string | null };

  function apple(answer: (url: URL) => Response) {
    const seen: Seen[] = [];
    const fetcher = (async (input: RequestInfo | URL, init?: RequestInit) => {
      const request = new Request(input, init);
      seen.push({ url: request.url, method: request.method, headers: request.headers, body: init?.body ? String(init.body) : null });
      return answer(new URL(request.url));
    }) as typeof fetch;
    return { seen, fetcher };
  }

  async function sender(fetcher: typeof fetch, environment: "development" | "production" = "development", environments?: EnvironmentStore, activityEnvironments?: EnvironmentStore) {
    const { pem } = await testKey();
    return new APNsPushSender({ keyP8: pem, keyID: "K", teamID: "T", topic: "com.example.App.push-type.nowplaying", environment }, fetcher, undefined, environments, activityEnvironments);
  }

  function memory(): EnvironmentStore & { saved?: APNsEnvironment } {
    const store = {
      saved: undefined as APNsEnvironment | undefined,
      get: async () => store.saved,
      put: async (environment: APNsEnvironment) => void (store.saved = environment),
    };
    return store;
  }

  it("makes a channel that keeps its latest message, on the management host and port of each environment", async () => {
    const { seen, fetcher } = apple(() => new Response(null, { status: 201, headers: { "apns-channel-id": "dHN0LWNoYW5uZWw=" } }));
    const apns = await sender(fetcher);
    expect(await apns.createChannel("production")).toEqual({ status: 201, channel: { id: "dHN0LWNoYW5uZWw=", environment: "production" } });
    expect(await apns.createChannel("development")).toEqual({ status: 201, channel: { id: "dHN0LWNoYW5uZWw=", environment: "development" } });
    expect(seen.map((s) => `${s.method} ${s.url}`)).toEqual([
      "POST https://api-manage-broadcast.push.apple.com:2196/1/apps/com.example.App/channels",
      "POST https://api-manage-broadcast.sandbox.push.apple.com:2195/1/apps/com.example.App/channels",
    ]);
    expect(seen[0].headers.get("authorization")).toMatch(/^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
    expect(JSON.parse(seen[0].body!)).toEqual({ "message-storage-policy": 1, "push-type": "LiveActivity" });
  });

  it("reports a refused channel with APNs' reason and no channel", async () => {
    const { fetcher } = apple(() => new Response(JSON.stringify({ reason: "TopicDisallowed" }), { status: 403 }));
    expect(await (await sender(fetcher)).createChannel("development")).toEqual({ status: 403, reason: "TopicDisallowed" });
    // A 201 without the channel's ID isn't a channel either.
    const { fetcher: noID } = apple(() => new Response(null, { status: 201 }));
    expect((await (await sender(noID)).createChannel("development")).channel).toBeUndefined();
  });

  it("deletes a channel in its own environment", async () => {
    const { seen, fetcher } = apple(() => new Response(null, { status: 204 }));
    expect(await (await sender(fetcher)).deleteChannel({ id: "Y2hhbg==", environment: "production" })).toEqual({ status: 204 });
    expect(`${seen[0].method} ${seen[0].url}`).toBe("DELETE https://api-manage-broadcast.push.apple.com:2196/1/apps/com.example.App/channels");
    expect(seen[0].headers.get("apns-channel-id")).toBe("Y2hhbg==");
  });

  it("sends a card's update on its channel, with the channel's headers and no topic", async () => {
    const { seen, fetcher } = apple(() => new Response(null, { status: 200 }));
    const update = makeActivityUpdate("", "id", content, 5, 1_794_000_000_000);
    expect(await (await sender(fetcher)).sendToChannel({ id: "Y2hhbg==", environment: "production" }, update)).toEqual({ status: 200 });
    expect(`${seen[0].method} ${seen[0].url}`).toBe("POST https://api-broadcast.push.apple.com/4/broadcasts/apps/com.example.App");
    const h = seen[0].headers;
    expect([h.get("apns-channel-id"), h.get("apns-push-type"), h.get("apns-priority"), h.get("apns-topic")]).toEqual(["Y2hhbg==", "liveactivity", "5", null]);
    expect(Number(h.get("apns-expiration"))).toBeGreaterThan(Date.now() / 1000);
    expect(JSON.parse(seen[0].body!)).toEqual(update.payload);
  });

  it("tries the usual push host when the broadcast host doesn't know the path", async () => {
    const { seen, fetcher } = apple((url) => new Response(null, { status: url.host.startsWith("api-broadcast") ? 404 : 200 }));
    const end = makeActivityEnd("", "id", content, 1_794_000_000_000);
    expect(await (await sender(fetcher)).sendToChannel({ id: "Y2hhbg==", environment: "development" }, end)).toEqual({ status: 200 });
    expect(seen.map((s) => new URL(s.url).host)).toEqual(["api-broadcast.sandbox.push.apple.com", "api.sandbox.push.apple.com"]);
  });

  it("sends a start naming a channel to that channel's environment only, and learns the cards' environment when told", async () => {
    const { seen, fetcher } = apple(() => new Response(JSON.stringify({ reason: "BadDeviceToken" }), { status: 400 }));
    const pushes = memory(), cards = memory();
    const apns = await sender(fetcher, "development", pushes, cards);
    const start = makeActivityStart("ab", { activityID: "id", macName: "Mac" }, content, "Y2hhbg==");
    expect(start.payload.aps["input-push-channel"]).toBe("Y2hhbg==");
    expect(start.payload.aps["input-push-token"]).toBeUndefined();
    expect(await apns.sendActivity(start, "development")).toEqual({ status: 400, reason: "BadDeviceToken" });
    expect(seen.map((s) => new URL(s.url).host)).toEqual(["api.sandbox.push.apple.com"]);   // no retry in production
    expect(cards.saved).toBeUndefined();
    await apns.learnActivityEnvironment("production");
    expect(cards.saved).toBe("production");
    expect(await apns.activityEnvironment()).toBe("production");
    // Only the cards': other pushes still go where they did.
    expect(pushes.saved).toBeUndefined();
    expect(await apns.environment()).toBe("development");
  });

  // 10 December 2026: on a TestFlight build the phone's Live Activity tokens
  // worked only in the sandbox and its Now Playing tokens only in production.
  it("learns where cards go and where Now Playing goes separately, so neither switches the other", async () => {
    const badToken = () => new Response(JSON.stringify({ reason: "BadDeviceToken" }), { status: 400 });
    // The sandbox knows the card's token, production the player's.
    const { seen, fetcher } = apple((url) => {
      const card = url.pathname.endsWith("/card-token");
      return url.host === "api.sandbox.push.apple.com" ? (card ? new Response(null, { status: 200 }) : badToken()) : card ? badToken() : new Response(null, { status: 200 });
    });
    const pushes = memory(), cards = memory();
    const apns = await sender(fetcher, "production", pushes, cards);
    // A card update to its own token: refused in production, delivered in the sandbox, which is kept for cards.
    expect(await apns.sendActivity(makeActivityUpdate("card-token", "id", content, 10))).toEqual({ status: 200 });
    expect(cards.saved).toBe("development");
    expect(pushes.saved).toBeUndefined();
    // The player's next update still goes straight to production.
    seen.length = 0;
    expect(await apns.send(makePush("update", "player-token", attributes))).toEqual({ status: 200 });
    expect(seen.map((s) => new URL(s.url).host)).toEqual(["api.push.apple.com"]);
    // And the next card update straight to the sandbox.
    seen.length = 0;
    expect(await apns.sendActivity(makeActivityUpdate("card-token", "id", content, 10))).toEqual({ status: 200 });
    expect(seen.map((s) => new URL(s.url).host)).toEqual(["api.sandbox.push.apple.com"]);
  });
});
