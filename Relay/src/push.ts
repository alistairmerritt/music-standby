// Remote Now Playing pushes, per Apple's "Publishing remote media sessions":
// push type `nowplaying`, topic `<bundle id>.push-type.nowplaying`, `start` to
// the push-to-start token, `update` and `end` to the session's own token.
//
// MockPushSender records pushes; APNsPushSender sends them. APNs answers only
// over HTTP/2, which a deployed Worker has and local workerd doesn't.

import { base64url } from "./crypto";
import type { HandBackRequest, NowPlayingAttributes } from "./protocol";

export type PushEvent = "start" | "update" | "end";

export interface Push {
  event: PushEvent;
  token: string;
  /** The full APNs body: {"aps": {...}}. */
  payload: { aps: { event: PushEvent; timestamp: number; attributes: NowPlayingAttributes | { id: string } } };
  sessionID: string;
}

export interface PushResult {
  status: number;
  /** APNs `reason`, e.g. BadDeviceToken. */
  reason?: string;
}

export interface PushSender {
  send(push: Push): Promise<PushResult>;
  sendAlert(push: AlertPush): Promise<PushResult>;
  sendBackground(push: BackgroundPush): Promise<PushResult>;
  /** With `environment`, sent there only, with no retry in the other (a start naming a channel of that environment). */
  sendActivity(push: ActivityPush, environment?: APNsEnvironment): Promise<PushResult>;
  /** Where card pushes and channels go first: the environment learned for the pairing's cards, else the configured one. See ActivityChannel. */
  activityEnvironment(): Promise<APNsEnvironment>;
  /** Keeps `environment` for the pairing's cards, as a card push delivered there would. */
  learnActivityEnvironment(environment: APNsEnvironment): Promise<void>;
  /** A new channel for one card; see ActivityChannel. */
  createChannel(environment: APNsEnvironment): Promise<ChannelResult>;
  deleteChannel(channel: ActivityChannel): Promise<PushResult>;
  /** A card's update or end, on its channel. */
  sendToChannel(channel: ActivityChannel, push: ActivityPush): Promise<PushResult>;
}

/**
 * A card's broadcast channel (iOS 18; Apple: "Setting up broadcast push
 * notifications"). A card started with `input-push-channel` takes its updates
 * and its end from the channel, so the relay needs no token from the app. A
 * pushed card's token comes only when iOS wakes the app for it, and on 10
 * December 2026 it didn't, twice, with the app suspended in memory: those
 * cards never changed again. A channel belongs to the APNs environment it was
 * made in.
 *
 * Cards have an environment of their own. On a TestFlight build that day, the
 * phone's Live Activity tokens worked only in the sandbox while its Now
 * Playing tokens worked only in production, so with one environment per
 * pairing each kind of push switched it back for the other, and every card
 * start first went to the wrong one (3.7 s at 16:27).
 */
export interface ActivityChannel {
  id: string;
  environment: APNsEnvironment;
}

export interface ChannelResult extends PushResult {
  /** Present when the channel was made (201). */
  channel?: ActivityChannel;
}

// MARK: Live Activity (experiment, 23 November 2026)
//
// A Live Activity can be started by a push while the app isn't running, and
// iOS shows it at once. The Now Playing session can't: one started or updated
// by push stays hidden until the open app asks for it. So when the Mac plays
// after a break, the relay puts a small card with the Mac's song and its
// controls on the Lock Screen instead of only reminding the person to open
// the app. Apple: "Starting and updating Live Activities with ActivityKit
// push notifications". Push type `liveactivity`, topic
// `<bundle id>.push-type.liveactivity`, `start` to the push-to-start token,
// `update` and `end` to the activity's own token.

/** The type iOS decodes `attributes` into: the Swift struct's name. */
export const ACTIVITY_ATTRIBUTES_TYPE = "MacPlaybackActivityAttributes";

/**
 * What the card shows; the Swift `MacPlaybackActivityAttributes.ContentState`.
 * Times are plain numbers (Unix seconds): ActivityKit decodes a `Date` as
 * seconds since 2001, which nothing here should depend on.
 */
export interface ActivityContent {
  title: string;
  artist: string;
  album: string;
  /** For the app's artwork cache, which the Now Playing extension fills; "" without. */
  artworkID: string;
  isPlaying: boolean;
  /** Seconds into the song at `capturedAt`. */
  elapsed: number;
  /** Unix seconds. */
  capturedAt: number;
  duration: number;
  canGoNext: boolean;
}

/** The card's fixed part; the Swift `MacPlaybackActivityAttributes`. */
export interface ActivityAttributes {
  /** The relay's id for this card, so the phone's token can be matched to it. */
  activityID: string;
  macName: string;
}

export type ActivityEvent = "start" | "update" | "end";

export interface ActivityPush {
  event: ActivityEvent;
  token: string;
  activityID: string;
  /** 10 is delivered at once and counts against iOS's hourly budget; 5 doesn't. */
  priority: 5 | 10;
  payload: {
    aps: {
      event: ActivityEvent;
      timestamp: number;
      "content-state": ActivityContent;
      "attributes-type"?: string;
      attributes?: ActivityAttributes;
      alert?: { title: string; body: string };
      /** iOS 18: start, and hand the app a token for the updates. */
      "input-push-token"?: 1;
      /** iOS 18: start, listening on this channel for the updates instead. */
      "input-push-channel"?: string;
      /** Unix seconds: when the card counts as out of date. */
      "stale-date"?: number;
      /** Unix seconds: when an ended card leaves the Lock Screen. */
      "dismissal-date"?: number;
    };
  };
}

/** The card goes out of date after this long without an update (paused). */
export const ACTIVITY_STALE_AFTER_S = 30 * 60;

/**
 * Starts the card. Apple requires an alert on a push-started Live Activity, so
 * it says what happened; no sound, like the reminder it replaces. With a
 * channel, the card listens there for updates; without, iOS hands the app a
 * token for them.
 */
export function makeActivityStart(token: string, attributes: ActivityAttributes, content: ActivityContent, channelID?: string, now = Date.now()): ActivityPush {
  const timestamp = Math.floor(now / 1000);
  return {
    event: "start",
    token,
    activityID: attributes.activityID,
    priority: 10,
    payload: {
      aps: {
        event: "start",
        timestamp,
        "content-state": content,
        "attributes-type": ACTIVITY_ATTRIBUTES_TYPE,
        attributes,
        alert: { title: `Music playing on ${attributes.macName}`, body: "Play, pause and skip from your Lock Screen." },
        ...(channelID ? { "input-push-channel": channelID } : { "input-push-token": 1 as const }),
        "stale-date": timestamp + ACTIVITY_STALE_AFTER_S,
      },
    },
  };
}

export function makeActivityUpdate(token: string, activityID: string, content: ActivityContent, priority: 5 | 10, now = Date.now()): ActivityPush {
  const timestamp = Math.floor(now / 1000);
  return {
    event: "update",
    token,
    activityID,
    priority,
    payload: { aps: { event: "update", timestamp, "content-state": content, "stale-date": timestamp + ACTIVITY_STALE_AFTER_S } },
  };
}

/** Ends the card and takes it off the Lock Screen at once. */
export function makeActivityEnd(token: string, activityID: string, content: ActivityContent, now = Date.now()): ActivityPush {
  const timestamp = Math.floor(now / 1000);
  return {
    event: "end",
    token,
    activityID,
    priority: 10,
    payload: { aps: { event: "end", timestamp, "content-state": content, "dismissal-date": timestamp } },
  };
}

/**
 * An ordinary notification to the app, not a Now Playing push: the reminder
 * to open it. iOS shows a remote session only once the app has asked while
 * open, so a dismissed player stays hidden until the app is opened.
 */
export interface AlertPush {
  token: string;
  /** Each reminder replaces the last, so they never pile up. */
  collapseID: string;
  payload: {
    aps: {
      alert: { title: string; body: string };
      "thread-id": string;
      /** The app's notification category: buttons the app registers for it. */
      category?: string;
      "interruption-level": "time-sensitive";
      "relevance-score": number;
      /** Also wakes the app in the background (the reminder). */
      "content-available"?: 1;
    };
    /** Continue from iPhone's notification (API-v1 §14). */
    handBack?: HandBackRequest;
  };
}

/**
 * A background push: it wakes the app without showing anything, and needs no
 * notification permission. iOS delivers it when it sees fit (API-v1 §14).
 */
export interface BackgroundPush {
  token: string;
  payload: { aps: { "content-available": 1 }; handBack: HandBackRequest };
}

export const REMINDER_ID = "mac-playing";
export const HAND_BACK_ID = "hand-back";

/** Continue from iPhone, first try: wake the app to hand the music back. */
export function makeHandBackWake(token: string, request: HandBackRequest): BackgroundPush {
  return { token, payload: { aps: { "content-available": 1 }, handBack: request } };
}

/**
 * Continue from iPhone, second try, when the background push got no answer:
 * a notification whose tap hands back. Time Sensitive and silent, like the
 * reminder, and one at a time. Its category gives it the app's Continue on
 * Mac button, which Apple Watch shows too: a phone in StandBy is locked, so
 * with a watch worn its notifications go to the watch (13 Nov 2026). The body
 * doesn't say "tap" for that reason.
 */
export function makeHandBackAlert(token: string, macName: string, request: HandBackRequest): AlertPush {
  return {
    token,
    collapseID: HAND_BACK_ID,
    payload: {
      aps: {
        alert: { title: `Continue on ${macName}?`, body: "Play this song on your Mac from where you are." },
        "thread-id": HAND_BACK_ID,
        category: HAND_BACK_ID,
        "interruption-level": "time-sensitive",
        "relevance-score": 1,
      },
      handBack: request,
    },
  };
}

/**
 * No sound: the reminder should be noticed, not heard. Time Sensitive, so it
 * shows during a Focus, in a scheduled Summary and in StandBy: as an ordinary
 * ("active") alert it went straight to Notification Centre whenever a Focus
 * was on, which in StandBy is most of the time (seen 12 Nov 2026). The app
 * carries the Time Sensitive entitlement; the person can still turn it off
 * per app or per Focus in Settings.
 */
export function makeReminder(token: string, macName: string): AlertPush {
  return {
    token,
    collapseID: REMINDER_ID,
    payload: {
      aps: {
        alert: { title: `Music playing on ${macName}`, body: "Tap to show it on your Lock Screen and in StandBy." },
        "thread-id": REMINDER_ID,
        "interruption-level": "time-sensitive",
        "relevance-score": 1,
        // Wakes the app too, so it can show the player without a tap.
        "content-available": 1,
      },
    },
  };
}

export function makePush(event: PushEvent, token: string, attributes: NowPlayingAttributes, now = Date.now()): Push {
  return {
    event,
    token,
    sessionID: attributes.id,
    payload: {
      aps: {
        event,
        timestamp: Math.floor(now / 1000),
        attributes: event === "end" ? { id: attributes.id } : attributes,
      },
    },
  };
}

/** True when APNs says the token will never work again. */
export function tokenIsDead(result: PushResult): boolean {
  return result.status === 410 || (result.status === 400 && (result.reason === "BadDeviceToken" || result.reason === "DeviceTokenNotForTopic"));
}

/** A channel being made or deleted, as MockPushSender records it. */
export interface ChannelOperation {
  operation: "create" | "delete";
  channel: ActivityChannel;
}

/** What MockPushSender records: a push (a card's with the channel it went on, or the one environment it was sent to), or channel work. */
export type MockRecord = Push | AlertPush | BackgroundPush | (ActivityPush & { channel?: ActivityChannel; environment?: APNsEnvironment }) | ChannelOperation;

/** Records pushes instead of sending them. `record` may answer for APNs, as tests do for a dead token; otherwise success. */
export class MockPushSender implements PushSender {
  constructor(
    private readonly record: (push: MockRecord) => Promise<PushResult | void>,
    private readonly activityEnvironments?: EnvironmentStore,
  ) {}
  async send(push: Push): Promise<PushResult> {
    return (await this.record(push)) ?? { status: 200 };
  }
  async sendAlert(push: AlertPush): Promise<PushResult> {
    return (await this.record(push)) ?? { status: 200 };
  }
  async sendBackground(push: BackgroundPush): Promise<PushResult> {
    return (await this.record(push)) ?? { status: 200 };
  }
  async sendActivity(push: ActivityPush, environment?: APNsEnvironment): Promise<PushResult> {
    return (await this.record(environment ? { ...push, environment } : push)) ?? { status: 200 };
  }
  async activityEnvironment(): Promise<APNsEnvironment> {
    return (await this.activityEnvironments?.get()) ?? "development";
  }
  async learnActivityEnvironment(environment: APNsEnvironment): Promise<void> {
    await this.activityEnvironments?.put(environment);
  }
  async createChannel(environment: APNsEnvironment): Promise<ChannelResult> {
    const channel = { id: btoa(`mock-${crypto.randomUUID()}`), environment };
    const refused = await this.record({ operation: "create", channel });
    return refused && (refused.status < 200 || refused.status >= 300) ? refused : { status: 201, channel };
  }
  async deleteChannel(channel: ActivityChannel): Promise<PushResult> {
    return (await this.record({ operation: "delete", channel })) ?? { status: 204 };
  }
  async sendToChannel(channel: ActivityChannel, push: ActivityPush): Promise<PushResult> {
    return (await this.record({ ...push, channel })) ?? { status: 200 };
  }
}

export type APNsEnvironment = "development" | "production";

export interface APNsConfig {
  keyP8: string;
  keyID: string;
  teamID: string;
  topic: string;
  /** The app's own topic for alert pushes; defaults to `topic` without ".push-type.nowplaying". */
  appTopic?: string;
  /** Where a pairing's pushes go until one has been delivered elsewhere. */
  environment: APNsEnvironment;
}

/**
 * Which APNs environment a pairing's phone turned out to use. Builds from Xcode
 * get sandbox tokens; TestFlight and App Store builds get production ones, and
 * nothing in a token says which. Every token of one phone comes from one build,
 * so one answer per pairing is enough.
 */
export interface EnvironmentStore {
  get(): Promise<APNsEnvironment | undefined>;
  put(environment: APNsEnvironment): Promise<void>;
}

/** A signed provider token, with what it was signed for and when. */
export interface ProviderToken {
  token: string;
  issuedAt: number;
  keyID: string;
  teamID: string;
}

/**
 * Where the provider token comes from: one for the whole relay, signed by the
 * directory. APNs answers 429 TooManyProviderTokenUpdates to more than one new
 * token for a key every 20 minutes, whoever sends it. Until 23 December 2026
 * each pairing signed its own, and two Macs were enough to lose pushes.
 */
export interface ProviderTokenStore {
  get(): Promise<ProviderToken | undefined>;
  put(token: ProviderToken | undefined): Promise<void>;
}

/** Apple: refresh no more than once every 20 minutes, and within 60. */
const PROVIDER_TOKEN_REUSE_MS = 30 * 60 * 1000;

/** Before a push APNs couldn't take just then is sent once more. */
const APNS_RETRY_MS = 1_000;

export class APNsPushSender implements PushSender {
  private jwt?: ProviderToken;
  private learned?: APNsEnvironment;
  private learnedForCards?: APNsEnvironment;

  constructor(
    private readonly config: APNsConfig,
    // Called through a wrapper: Workers throw "Illegal invocation" when the
    // global fetch is called as a method of another object.
    private readonly fetcher: typeof fetch = (input, init) => fetch(input, init),
    private readonly store?: ProviderTokenStore,
    private readonly environments?: EnvironmentStore,
    /** The pairing's cards' own; see ActivityChannel. */
    private readonly activityEnvironments?: EnvironmentStore,
  ) {}

  /** The host pushes go to first: the environment learned, else the configured one. */
  get host(): string {
    return hostFor(this.learned ?? this.config.environment);
  }

  /** The environment the next push goes to first. */
  async environment(): Promise<APNsEnvironment> {
    this.learned ??= await this.environments?.get();
    return this.learned ?? this.config.environment;
  }

  async activityEnvironment(): Promise<APNsEnvironment> {
    this.learnedForCards ??= await this.activityEnvironments?.get();
    return this.learnedForCards ?? this.config.environment;
  }

  async send(push: Push): Promise<PushResult> {
    return this.post(push.token, this.headers(push, await this.providerToken()), push.payload);
  }

  async sendAlert(push: AlertPush): Promise<PushResult> {
    return this.post(push.token, this.alertHeaders(push, await this.providerToken()), push.payload);
  }

  async sendBackground(push: BackgroundPush): Promise<PushResult> {
    return this.post(push.token, this.backgroundHeaders(await this.providerToken()), push.payload);
  }

  async sendActivity(push: ActivityPush, environment?: APNsEnvironment): Promise<PushResult> {
    const headers = this.activityHeaders(push, await this.providerToken());
    if (environment) return this.attempt(environment, push.token, headers, push.payload);
    return this.post(push.token, headers, push.payload, "cards");
  }

  async learnActivityEnvironment(environment: APNsEnvironment): Promise<void> {
    if (this.learnedForCards !== environment) console.log(`push: cards' tokens are for APNs ${environment}; using it for cards from now on`);
    this.learnedForCards = environment;
    await this.activityEnvironments?.put(environment);
  }

  /**
   * Apple: "Sending channel management requests to APNs". The channel keeps
   * its most recent message, so a card that subscribes a moment after an
   * update still gets it; one card per channel, so nothing else hears it.
   */
  async createChannel(environment: APNsEnvironment): Promise<ChannelResult> {
    const response = await this.fetcher(`${manageHostFor(environment)}/1/apps/${this.appTopic}/channels`, {
      method: "POST",
      headers: { authorization: `bearer ${await this.providerToken()}`, "content-type": "application/json" },
      body: JSON.stringify({ "message-storage-policy": 1, "push-type": "LiveActivity" }),
    });
    const id = response.headers.get("apns-channel-id");
    if (response.status === 201 && id) return { status: 201, channel: { id, environment } };
    return this.failure(response);
  }

  async deleteChannel(channel: ActivityChannel): Promise<PushResult> {
    const response = await this.fetcher(`${manageHostFor(channel.environment)}/1/apps/${this.appTopic}/channels`, {
      method: "DELETE",
      headers: { authorization: `bearer ${await this.providerToken()}`, "apns-channel-id": channel.id },
    });
    return response.ok ? { status: response.status } : this.failure(response);
  }

  /**
   * Apple: "Sending broadcast push notification requests to APNs". The page
   * lists the usual push hosts, but its examples go to `api-broadcast`, which
   * has its own DNS name; that's tried first, and the usual host if it
   * doesn't know the path.
   */
  async sendToChannel(channel: ActivityChannel, push: ActivityPush): Promise<PushResult> {
    const result = await this.broadcast(channel, push);
    if (!wasBusy(result)) return result;
    await new Promise((resolve) => setTimeout(resolve, APNS_RETRY_MS));
    return this.broadcast(channel, push);
  }

  private async broadcast(channel: ActivityChannel, push: ActivityPush): Promise<PushResult> {
    const init = { method: "POST", headers: this.channelHeaders(channel, push, await this.providerToken()), body: JSON.stringify(push.payload) };
    let response = await this.fetcher(`${broadcastHostFor(channel.environment)}/4/broadcasts/apps/${this.appTopic}`, init);
    if (response.status === 404) response = await this.fetcher(`${hostFor(channel.environment)}/4/broadcasts/apps/${this.appTopic}`, init);
    return response.ok ? { status: response.status } : this.failure(response);
  }

  channelHeaders(channel: ActivityChannel, push: ActivityPush, jwt: string): Record<string, string> {
    return {
      authorization: `bearer ${jwt}`,
      "apns-channel-id": channel.id,
      "apns-push-type": "liveactivity",
      "apns-priority": String(push.priority),
      // As for a card's own token. Allowed because the channel stores its most recent message.
      "apns-expiration": String(Math.floor(Date.now() / 1000) + 2 * 60),
      "content-type": "application/json",
    };
  }

  activityHeaders(push: ActivityPush, jwt: string): Record<string, string> {
    return {
      authorization: `bearer ${jwt}`,
      "apns-push-type": "liveactivity",
      "apns-topic": `${this.appTopic}.push-type.liveactivity`,
      "apns-priority": String(push.priority),
      // Like the reminder: a card that turns up minutes after the music started is noise.
      "apns-expiration": String(Math.floor(Date.now() / 1000) + 2 * 60),
      "content-type": "application/json",
    };
  }

  /** Apple: a background push must have priority 5 and the app's own topic. */
  backgroundHeaders(jwt: string): Record<string, string> {
    return {
      authorization: `bearer ${jwt}`,
      "apns-push-type": "background",
      "apns-topic": this.appTopic,
      "apns-priority": "5",
      // The request is forgotten after 2 minutes; a later wake would surprise.
      "apns-expiration": String(Math.floor(Date.now() / 1000) + 2 * 60),
      "content-type": "application/json",
    };
  }

  private get appTopic(): string {
    return this.config.appTopic ?? this.config.topic.replace(/\.push-type\.nowplaying$/, "");
  }

  alertHeaders(push: AlertPush, jwt: string): Record<string, string> {
    return {
      authorization: `bearer ${jwt}`,
      "apns-push-type": "alert",
      "apns-topic": this.appTopic,
      "apns-priority": "10",
      "apns-collapse-id": push.collapseID,
      // A reminder that arrives much later than the music started is noise;
      // a hand-back prompt outlives its request by no more than that request.
      "apns-expiration": String(Math.floor(Date.now() / 1000) + (push.collapseID === HAND_BACK_ID ? 2 : 10) * 60),
      "content-type": "application/json",
    };
  }

  /**
   * APNs answers BadDeviceToken to a token sent to the wrong environment
   * (Apple: "…and that the token matches the environment"), so that answer is
   * tried once against the other one. Delivered there, that environment is
   * kept for the pairing, or for its cards (see ActivityChannel). Refused by
   * both, the token is dead as before.
   */
  private async post(token: string, headers: Record<string, string>, payload: unknown, kind: "pushes" | "cards" = "pushes"): Promise<PushResult> {
    const first = kind === "cards" ? await this.activityEnvironment() : await this.environment();
    const result = await this.attempt(first, token, headers, payload);
    if (result.status !== 400 || result.reason !== "BadDeviceToken") return result;
    const other: APNsEnvironment = first === "production" ? "development" : "production";
    const retry = await this.attempt(other, token, headers, payload);
    if (retry.status >= 200 && retry.status < 300) {
      if (kind === "cards") {
        await this.learnActivityEnvironment(other);
      } else {
        console.log(`push: token is for APNs ${other}, not ${first}; using ${other} from now on`);
        this.learned = other;
        await this.environments?.put(other);
      }
    }
    return retry;
  }

  /** Once more when APNs was busy: a lost update leaves the Lock Screen wrong until the next change. */
  private async attempt(environment: APNsEnvironment, token: string, headers: Record<string, string>, payload: unknown): Promise<PushResult> {
    const result = await this.once(environment, token, headers, payload);
    if (!wasBusy(result)) return result;
    await new Promise((resolve) => setTimeout(resolve, APNS_RETRY_MS));
    return this.once(environment, token, headers, payload);
  }

  private async once(environment: APNsEnvironment, token: string, headers: Record<string, string>, payload: unknown): Promise<PushResult> {
    const response = await this.fetcher(`${hostFor(environment)}/3/device/${token}`, {
      method: "POST",
      headers,
      body: JSON.stringify(payload),
    });
    if (response.ok) return { status: response.status };
    return this.failure(response);
  }

  /** APNs' status and reason; an expired provider token is forgotten so the next push signs a new one. */
  private async failure(response: Response): Promise<PushResult> {
    let reason: string | undefined;
    try {
      reason = ((await response.json()) as { reason?: string }).reason;
    } catch {
      // APNs always sends JSON on failure; anything else is a transport problem.
    }
    if (response.status === 403 && reason === "ExpiredProviderToken") {
      this.jwt = undefined;
      await this.store?.put(undefined);
    }
    return { status: response.status, reason };
  }

  headers(push: Push, jwt: string): Record<string, string> {
    return {
      authorization: `bearer ${jwt}`,
      "apns-push-type": "nowplaying",
      "apns-topic": this.config.topic,
      "apns-priority": "10",
      // A Lock Screen update delivered minutes late is worse than none.
      "apns-expiration": String(Math.floor(Date.now() / 1000) + 30),
      "content-type": "application/json",
    };
  }

  /** The relay's token, from memory or the store; signed here only when neither has one. */
  async providerToken(now = Date.now()): Promise<string> {
    if (this.usable(this.jwt, now)) return this.jwt.token;
    const stored = await this.store?.get();
    if (this.usable(stored, now)) {
      this.jwt = stored;
      return stored.token;
    }
    this.jwt = await signProviderToken(this.config, now);
    await this.store?.put(this.jwt);
    return this.jwt.token;
  }

  private usable(token: ProviderToken | undefined, now: number): token is ProviderToken {
    return isUsable(token, this.config, now);
  }
}

/** Signed for this key and team, and not due for another yet. */
export function isUsable(token: ProviderToken | undefined, { keyID, teamID }: { keyID: string; teamID: string }, now = Date.now()): token is ProviderToken {
  if (!token || token.keyID !== keyID || token.teamID !== teamID) return false;
  const age = now - token.issuedAt;
  // A little ahead is another object's clock.
  return age >= -60_000 && age < PROVIDER_TOKEN_REUSE_MS;
}

/** An ES256 JWT for APNs. */
export async function signProviderToken({ keyP8, keyID, teamID }: { keyP8: string; keyID: string; teamID: string }, now = Date.now()): Promise<ProviderToken> {
  const header = base64url(new TextEncoder().encode(JSON.stringify({ alg: "ES256", kid: keyID })));
  const claims = base64url(new TextEncoder().encode(JSON.stringify({ iss: teamID, iat: Math.floor(now / 1000) })));
  const key = await crypto.subtle.importKey("pkcs8", pemToBytes(keyP8), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  // Web Crypto gives the raw r‖s signature JWS wants.
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(`${header}.${claims}`));
  return { token: `${header}.${claims}.${base64url(signature)}`, issuedAt: now, keyID, teamID };
}

/** Refused for now, not for what was sent. Not TooManyRequests: that's this device having had too many. */
function wasBusy({ status, reason }: PushResult): boolean {
  return status === 500 || status === 503 || reason === "TooManyProviderTokenUpdates";
}

function hostFor(environment: APNsEnvironment): string {
  return environment === "production" ? "https://api.push.apple.com" : "https://api.sandbox.push.apple.com";
}

function broadcastHostFor(environment: APNsEnvironment): string {
  return environment === "production" ? "https://api-broadcast.push.apple.com" : "https://api-broadcast.sandbox.push.apple.com";
}

/** Channel management has its own hosts and ports. */
function manageHostFor(environment: APNsEnvironment): string {
  return environment === "production" ? "https://api-manage-broadcast.push.apple.com:2196" : "https://api-manage-broadcast.sandbox.push.apple.com:2195";
}

function pemToBytes(pem: string): Uint8Array {
  const body = pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  return Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
}
