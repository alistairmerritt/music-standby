import { DurableObject } from "cloudflare:workers";
import { bearer, hex, newToken, parseToken, randomBytes, sameHash, sha256Hex, sign, verifySignature, newPairingCode } from "./crypto";
import { directory, type Env } from "./env";
import { HttpError, empty, errorResponse, json, readJSON } from "./http";
import {
  ARTWORK_ID,
  HEX_TOKEN,
  PROTOCOL_VERSION,
  isAck,
  isCommand,
  isPlaybackMessage,
  stateOf,
  type CommandAck,
  type DeviceIdentity,
  type MacFrame,
  type NowPlayingAttributes,
  type PairedMac,
  type PlaybackMessage,
  type RelayFrame,
  type RemoteCommand,
  type TrackMetadata,
  type HandBackRequest,
  isHandBackStatus,
  isHandBackLibraryItem,
  isLibraryChoice,
  isUUID,
} from "./protocol";
import {
  APNsPushSender,
  MockPushSender,
  REMINDER_ID,
  makeHandBackAlert,
  makeActivityEnd,
  makeActivityStart,
  makeActivityUpdate,
  makeHandBackWake,
  makePush,
  makeReminder,
  tokenIsDead,
  isUsable,
  type ActivityChannel,
  type ActivityContent,
  type ActivityPush,
  type ChannelResult,
  type AlertPush,
  type APNsEnvironment,
  type BackgroundPush,
  type ProviderToken,
  type Push,
  type PushEvent,
  type PushResult,
  type PushSender,
} from "./push";

// One Durable Object per pairing (one Mac, at most one phone). It holds the
// credentials' hashes, the Mac's WebSocket, the latest playback, the Now
// Playing session and its push tokens, recent command acks and artwork.

interface PairingRecord {
  pairingID: string;
  mac: DeviceIdentity;
  macTokenHash: string;
  phone?: DeviceIdentity;
  phoneTokenHash?: string;
  /** HMAC key for artwork capability URLs; changes with the pairing. */
  artworkKey: string;
  baseURL?: string;
  createdAt: number;
}

interface Claim {
  claimID: string;
  secretHash: string;
  phone: DeviceIdentity;
  expiresAt: number;
  status: "pending" | "approved" | "denied";
}

/**
 * One Now Playing session lasts as long as the pairing. iOS 27.2 shows a
 * session only once the app has asked for it while open, and a session started
 * by a push stays hidden. So Music stopping or quitting, a new listening
 * session, a long pause, or the Mac going away all update this session, with
 * the last track paused, rather than ending it for a replacement no one sees
 * (seen on an iPhone, 11 November 2026).
 */
/** Why the Mac isn't connected, for the phone (25 November 2026). */
type MacAway = "asleep" | "quit" | "lost";

interface Session {
  sessionID: string;
  listeningSessionID?: string;
  startedAt: number;
  /** Revision of the last state actually pushed. */
  pushedRevision: number;
  pausedSince?: number;
  /** Shown while the Mac reports no track, so the player isn't blanked. */
  lastTrack?: TrackMetadata;
  /** The Mac went away and the phone was told it paused; its next state is pushed whatever its revision. */
  macAway?: boolean;
  /** The artwork the phone was last pushed, to know when an update brings new artwork. */
  pushedArtworkID?: string;
  /** During a pause: when the phone was last pushed the paused state, by an update or the keep-alive. */
  keptAliveAt?: number;
  /** The phone paused the Mac to play the song itself (Continue on iPhone): no keep-alive until the Mac plays again. */
  musicOnPhone?: boolean;
}

interface PushTokens {
  start?: string;
  session?: { sessionID: string; token: string };
  /** The app's ordinary push token; present only while the phone wants reminders. */
  alert?: string;
  /** The same kind of token, whatever the reminder setting: for Continue from iPhone (API-v1 §14). */
  device?: string;
  /** Live Activity push-to-start token: present while the phone wants the card (experiment). */
  activityStart?: string;
  /** The card now on the phone, with the token iOS gave it for updates. */
  activity?: { activityID: string; token: string };
}

/** The Live Activity the relay last started (experiment, 23 Nov 2026). */
interface ActivityRecord {
  activityID: string;
  startedAt: number;
  /** What the card was last told, so only visible changes are pushed. */
  shown: { trackID?: string; isPlaying: boolean; artworkID?: string };
  /** The content the card should show now, for the token's catch-up and for `end`. */
  content: ActivityContent;
  /** The content last delivered to the phone, as JSON. */
  delivered: string;
  /**
   * The card's own broadcast channel, when it was started on one: updates and
   * the end go there, with no token from the phone. See ActivityChannel.
   */
  channel?: ActivityChannel;
}

/** What both hand-back pushes carry for the app. */
function handBackRequestFor(handBack: HandBack): HandBackRequest {
  const request: HandBackRequest = { requestID: handBack.requestID, expiresAt: iso(handBack.expiresAt) };
  if (handBack.library) request.library = handBack.library;
  if (handBack.remember !== undefined) request.remember = handBack.remember;
  return request;
}

/** A Continue from iPhone request the relay is working on (API-v1 §14). */
interface HandBack {
  requestID: string;
  askedAt: number;
  /** When to show the notification if the phone hasn't answered the background push. */
  notifyAt: number;
  /** When the request is forgotten. */
  expiresAt: number;
  /** The phone has sent a status, so no notification is needed. */
  answered: boolean;
  notified: boolean;
  /** Passed on to the phone in both pushes (HandBackRequest). */
  library?: string;
  remember?: boolean;
}

interface StoredArtwork {
  contentType: string;
  data: ArrayBuffer;
}

interface RecordedPush {
  at: string;
  event: PushEvent | "reminder" | "hand-back" | "hand-back-alert" | "activity-start" | "activity-update" | "activity-end" | "channel-create" | "channel-delete";
  sessionID: string;
  status: number;
  /** Absent for channel work. */
  payload?: Push["payload"] | AlertPush["payload"] | BackgroundPush["payload"] | ActivityPush["payload"];
  /** A card's push on its channel, or the channel made or deleted. */
  channel?: string;
  /** The one APNs environment a push was sent to, or a channel's. */
  environment?: APNsEnvironment;
  /** Live Activity pushes: the APNs priority. */
  priority?: number;
  collapseID?: string;
  /** A card's start: whether the relay had recorded the card as it sent the push. */
  knownToRelay?: boolean;
}

const ARTWORK_MAX_BYTES = 1024 * 1024;
/**
 * Covers kept for each Mac: enough for skipping back and forth. The phone keeps
 * its own, and one that's gone is asked for again when its song plays. It was
 * 64, about 6 MB for every Mac ever paired: the free plan's 5 GB would have
 * been full at some 800 of them (24 December 2026).
 */
const ARTWORK_KEEP = 16;
/**
 * A GET for artwork the Mac was asked for this recently waits for the upload
 * instead of answering 404 at once. The phone learns an artwork id from the
 * same state that makes the relay ask, so it can ask first: seen on an
 * iPhone, one download got 404 and another 100 ms later got the image.
 */
const ARTWORK_PENDING_MS = 10_000;
const ARTWORK_UPLOAD_WAIT_MS = 3_000;
/**
 * iOS takes an update's artwork from the Now Playing extension about 1.07 s
 * after the update, but suspends the extension about 1.0 s after it, and
 * doesn't wake it for artwork. So artwork in the last update of a burst never
 * showed (seen on an iPhone, 11 Nov 2026). The same update pushed again this
 * long after keeps the extension awake past that moment; it has cached the
 * image by then.
 */
const ARTWORK_FOLLOW_UP_MS = 700;
/**
 * An extension woken after minutes asleep can take longer than that to
 * download the image: on the first TestFlight build (12 Nov 2026), the first
 * song after the phone had slept got its title but not its artwork, and later
 * songs got both. So when the phone downloads the artwork of the update it was
 * last pushed, that update goes again this long after the download, by when
 * the image is cached. Once per artwork; a download before the update is
 * pushed doesn't count.
 */
const ARTWORK_DOWNLOAD_FOLLOW_UP_MS = 1000;
/**
 * A cover the phone already has isn't downloaded again, so nothing sent the
 * card's update for it a second time, and a lone low-priority update doesn't
 * always show: on 10 December 2026 a song whose cover the phone had from a song
 * eight minutes earlier showed no cover on the card, while every new cover
 * that morning, sent twice, showed. So an update that brings only the cover
 * goes again this long after, unless the phone has downloaded the cover since
 * (that download's follow-up sends it). About when that follow-up would go:
 * the download comes within a few hundred ms of the update.
 */
const ARTWORK_REPEAT_MS = 1500;
/**
 * The Mac can say it's playing a moment before it says what: at 16:27 on 10
 * December 2026 its first state had no song, a new Now Playing session had
 * none to fall back on, and the card started on it said "Nothing playing"
 * for about 20 s. So a card waits for a state with the song, or this long.
 */
const ACTIVITY_SONG_WAIT_MS = 5_000;
/**
 * A card started on its channel listens there only once iOS has started it,
 * so an update in the first moments can miss it: that day the catch-up sent
 * 0.9 s after the start never showed, and the song came only with the next
 * update, 11 s later. Whatever the card was sent in this long after its start
 * goes again at the end of it.
 */
const ACTIVITY_SETTLE_MS = 2_500;
/** A card the relay started less than this long ago isn't replaced when music starts again; see `musicStarted`. */
const ACTIVITY_START_GAP_MS = 30_000;
const ACKS_KEEP = 50;
const PUSHES_KEEP = 100;

/** Open apps per pairing: one, and room for connections that died unnoticed. */
const MAX_PHONE_SOCKETS = 4;

/** Kept with a phone's socket through hibernation. */
interface PhoneSocket {
  since: number;
  /** SHA-256 of the state last sent. */
  sent?: string;
}

function closeSocket(ws: WebSocket, code: number, reason: string): void {
  try {
    ws.close(code, reason);
  } catch {
    // already closing
  }
}

export class Pairing extends DurableObject<Env> {
  /** The last telling of the phone, so the next waits for it. */
  private telling: Promise<void> = Promise.resolve();
  /** Commands waiting for the Mac's ack, by lowercased command id. */
  private waiters = new Map<string, { promise: Promise<CommandAck>; resolve: (ack: CommandAck) => void; forget: ReturnType<typeof setTimeout> }>();
  /** Artwork ids asked for since this instance woke, with when. */
  private requested = new Map<string, number>();
  /** Artwork GETs waiting for the Mac's upload, by artwork id. */
  private artworkWaiters = new Map<string, Set<() => void>>();
  /** Kept so pushes reuse one provider token; see ProviderTokenStore. */
  private apns?: APNsPushSender;
  /** The artwork a download follow-up is waiting or was sent for, and when it started; see ARTWORK_DOWNLOAD_FOLLOW_UP_MS. */
  private downloadFollowUp?: { artworkID: string; startedAt: number };

  private get songWait(): number {
    return Number(this.env.ACTIVITY_SONG_WAIT_MS ?? ACTIVITY_SONG_WAIT_MS);
  }
  private get ackTimeout(): number {
    return Number(this.env.ACK_TIMEOUT_MS ?? 1200);
  }
  private get disconnectGrace(): number {
    return Number(this.env.DISCONNECT_GRACE_MS ?? 60_000);
  }
  /** 0, the default, keeps a paused session for good; see `Session`. */
  private get pausedTimeout(): number {
    return Number(this.env.PAUSED_TIMEOUT_MS ?? 0);
  }
  /**
   * 8 minutes: iOS gives StandBy and the Lock Screen to the phone's own Apple
   * Music once the Mac has been paused about 7–8 minutes, and only opening the
   * app wins them back (seen on an iPhone, 17 November 2026). Was 30 minutes,
   * which left a break of 8–30 minutes with neither the player nor a reminder.
   */
  private get remindAfter(): number {
    return Number(this.env.REMIND_AFTER_MS ?? 8 * 60_000);
  }
  /** 0, the default, turns the paused keep-alive off; see `keepAlive`. */
  private get keepAliveEvery(): number {
    return Number(this.env.PAUSED_KEEP_ALIVE_MS ?? 0);
  }
  private get keepAliveFor(): number {
    return Number(this.env.PAUSED_KEEP_ALIVE_FOR_MS ?? 60 * 60_000);
  }
  /** When the next keep-alive is due, or undefined when none is. */
  private keepAliveDue(session: Session): number | undefined {
    if (this.keepAliveEvery <= 0 || session.pausedSince === undefined || session.musicOnPhone) return undefined;
    const due = (session.keptAliveAt ?? session.pausedSince) + this.keepAliveEvery;
    return due < session.pausedSince + this.keepAliveFor ? due : undefined;
  }
  /** How long a background hand-back push gets before the notification. */
  private get handBackNotifyAfter(): number {
    return Number(this.env.HAND_BACK_NOTIFY_MS ?? 5_000);
  }
  private get handBackLifetime(): number {
    return Number(this.env.HAND_BACK_EXPIRY_MS ?? 2 * 60_000);
  }
  /**
   * A pairing whose Mac hasn't connected for this long is deleted, as if
   * unpaired, so apps deleted without unpairing don't leave their data here
   * for good (privacy policy, 16 November 2026).
   */
  private get abandonAfter(): number {
    return Number(this.env.ABANDON_AFTER_MS ?? 90 * 24 * 60 * 60_000);
  }

  // MARK: RPC from the Worker

  async create(pairingID: string, mac: DeviceIdentity, macTokenHash: string): Promise<void> {
    const record: PairingRecord = { pairingID, mac, macTokenHash, artworkKey: hex(randomBytes(32)), createdAt: Date.now() };
    await this.ctx.storage.put("record", record);
    // Device names stay out of the logs.
    console.log(`pairing ${short(pairingID)}: created`);
    await this.scheduleAlarm();
  }

  /** Records a claim made with this pairing's code. Nil if the pairing is gone. */
  async addClaim(claimID: string, phone: DeviceIdentity, secretHash: string, expiresAt: number): Promise<PairedMac | null> {
    const record = await this.record();
    if (!record) return null;
    const claims = await this.claims();
    claims[claimID] = { claimID, secretHash, phone, expiresAt, status: "pending" };
    await this.ctx.storage.put("claims", claims);
    this.sendToMac({ type: "pair-request", request: { claimID, phone, expiresAt: iso(expiresAt) } });
    await this.scheduleAlarm();
    console.log(`pairing ${short(record.pairingID)}: claim waiting for the Mac`);
    return { id: record.mac.id, name: record.mac.name };
  }

  // MARK: HTTP and WebSocket entry

  async fetch(request: Request): Promise<Response> {
    try {
      return await this.route(request);
    } catch (e) {
      if (e instanceof HttpError) return errorResponse(e);
      console.error(`pairing: unhandled ${(e as Error).message}`);
      return errorResponse(new HttpError(500, "internal"));
    } finally {
      // Reading changes nothing worth telling.
      if (request.method !== "GET") await this.tellPhones();
    }
  }

  private async route(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const path = url.pathname;
    const method = request.method;
    const record = await this.record();

    const artwork = /^\/v1\/artwork\/[0-9a-f]{32}\/([0-9a-f]{64})$/.exec(path);
    if (artwork && method === "GET") {
      if (!record) throw new HttpError(404, "not_found");
      return this.getArtwork(request, url, record, artwork[1]);
    }

    const token = bearer(request);
    const parsed = parseToken(token);
    if (!record || !parsed || !token) throw new HttpError(401, "unauthorized");
    const hash = await sha256Hex(token);

    if (parsed.kind === "claim") {
      const claim = /^\/v1\/pairing\/claim\/([0-9a-f]{32})$/.exec(path);
      if (!claim || method !== "GET") throw new HttpError(401, "unauthorized");
      return this.claimStatus(record, claim[1], hash);
    }

    const isMac = parsed.kind === "mac" && sameHash(hash, record.macTokenHash);
    const isPhone = parsed.kind === "phone" && sameHash(hash, record.phoneTokenHash);
    if (!isMac && !isPhone) throw new HttpError(401, "unauthorized");

    // Either side
    if (method === "DELETE" && path === "/v1/pairing") return this.unpair(record, isMac ? "mac" : "phone");
    if (method === "GET" && path === "/v1/dev/pushes" && this.env.DEV_ENDPOINTS === "1") {
      return json(200, { pushes: (await this.ctx.storage.get<RecordedPush[]>("pushes")) ?? [] });
    }

    if (isMac) {
      if (path === "/v1/mac/socket") return this.acceptMac(request, record);
      if (method === "POST" && path === "/v1/pairing/code") return this.newCode(record);
      const put = /^\/v1\/artwork\/([0-9a-f]{64})$/.exec(path);
      if (put && method === "PUT") {
        // Anyone may make a pairing. Until a phone is let in it keeps no pictures,
        // or a few addresses could fill the relay's storage.
        if (!record.phone) throw new HttpError(409, "invalid_request", "no phone is paired to show it");
        return this.putArtwork(request, put[1]);
      }
      throw new HttpError(404, "not_found");
    }

    // Phone
    if (method === "POST" && path === "/v1/commands") return this.command(request);
    if (method === "GET" && path === "/v1/session") return json(200, await this.sessionState(record));
    if (path === "/v1/session/socket") return this.acceptPhone(request, hash);
    if (method === "PUT" && path === "/v1/tokens/start") return this.putStartToken(request);
    if (method === "PUT" && path === "/v1/tokens/alert") return this.putAlertToken(request);
    if (method === "DELETE" && path === "/v1/tokens/alert") return this.deleteAlertToken();
    if (method === "PUT" && path === "/v1/tokens/device") return this.putDeviceToken(request);
    if (method === "PUT" && path === "/v1/tokens/activity-start") return this.putActivityStartToken(request);
    if (method === "DELETE" && path === "/v1/tokens/activity-start") return this.deleteActivityStartToken();
    if (method === "PUT" && path === "/v1/tokens/activity") return this.putActivityToken(request);
    const deleteActivity = /^\/v1\/tokens\/activity\/([^/]+)$/.exec(path);
    if (deleteActivity && method === "DELETE") return this.deleteActivityToken(decodeURIComponent(deleteActivity[1]));
    if (method === "POST" && path === "/v1/hand-back/status") return this.handBackStatus(request);
    if (method === "PUT" && path === "/v1/tokens/session") return this.putSessionToken(request, record);
    const deleteToken = /^\/v1\/tokens\/session\/([^/]+)$/.exec(path);
    if (deleteToken && method === "DELETE") return this.deleteSessionToken(decodeURIComponent(deleteToken[1]));
    if (method === "POST" && path === "/v1/session/end") return this.phoneEndsSession(request);
    if (method === "POST" && path === "/v1/activity/start") return this.phoneAsksForActivity(request);
    throw new HttpError(404, "not_found");
  }

  // MARK: Pairing

  private async newCode(record: PairingRecord): Promise<Response> {
    const code = newPairingCode();
    const expiresAt = await directory(this.env).registerCode(record.pairingID, code);
    console.log(`pairing ${short(record.pairingID)}: new pairing code issued`);
    return json(201, { code, expiresAt: iso(expiresAt) });
  }

  private async claimStatus(record: PairingRecord, claimID: string, secretHash: string): Promise<Response> {
    const claims = await this.claims();
    const claim = claims[claimID];
    if (!claim || !sameHash(secretHash, claim.secretHash)) throw new HttpError(410, "claim_expired");
    if (claim.expiresAt <= Date.now()) {
      delete claims[claimID];
      await this.ctx.storage.put("claims", claims);
      throw new HttpError(410, "claim_expired");
    }
    if (claim.status === "pending") return json(200, { status: "pending" });
    delete claims[claimID];
    await this.ctx.storage.put("claims", claims);
    if (claim.status === "denied") return json(200, { status: "denied" });

    // Approved: the phone's credential is minted now and handed over once.
    if (record.phoneTokenHash) {
      await this.endSession("phone_replaced");
      await this.ctx.storage.delete("tokens");
    }
    const phoneToken = newToken("phone", record.pairingID);
    record.phone = claim.phone;
    record.phoneTokenHash = await sha256Hex(phoneToken);
    await this.ctx.storage.put("record", record);
    this.closePhones(); // after the change, so the last phone can't slip back in
    this.sendToMac({ type: "paired", phone: claim.phone });
    console.log(`pairing ${short(record.pairingID)}: paired with a phone`);
    const [ws, playback] = [this.macSocket(), await this.ctx.storage.get<PlaybackMessage>("playback")];
    if (ws && playback) await this.askForArtwork(ws, playback);
    return json(200, { status: "approved", pairingID: record.pairingID, phoneToken, mac: { id: record.mac.id, name: record.mac.name } });
  }

  private async decide(claimID: string, approved: boolean): Promise<void> {
    const claims = await this.claims();
    const claim = claims[claimID];
    if (!claim || claim.status !== "pending" || claim.expiresAt <= Date.now()) {
      this.sendToMac({ type: "error", error: { code: "claim_expired", message: `no pending claim ${claimID}` } });
      return;
    }
    claim.status = approved ? "approved" : "denied";
    await this.ctx.storage.put("claims", claims);
    console.log(`pairing: claim ${short(claimID)} ${claim.status} on the Mac`);
  }

  private async unpair(record: PairingRecord, by: "mac" | "phone" | "relay"): Promise<Response> {
    await this.endSession("unpaired");
    for (const ws of this.ctx.getWebSockets("mac")) {
      try {
        ws.send(JSON.stringify({ type: "revoked", reason: "unpaired" } satisfies RelayFrame));
        ws.close(4410, "revoked");
      } catch {
        // already closing
      }
    }
    await directory(this.env).removeCodeFor(record.pairingID);
    await this.ctx.storage.deleteAlarm();
    await this.ctx.storage.deleteAll();
    this.closePhones();
    const why = by === "relay" ? "deleted after its Mac stayed away too long" : `unpaired by the ${by}`;
    console.log(`pairing ${short(record.pairingID)}: ${why}; all credentials revoked`);
    return empty();
  }

  // MARK: Phone WebSocket

  /**
   * The app's view of this pairing while it's open (23 December 2026): what
   * `GET /v1/session` answers, once on connecting and then whenever it
   * changes. Asking every 5 s took 720 requests an hour from each open app.
   * The object hibernates in between, so an open app costs nothing while
   * nothing changes. Nothing is read from the phone here.
   */
  private async acceptPhone(request: Request, tokenHash: string): Promise<Response> {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      throw new HttpError(400, "invalid_request", "expected a WebSocket upgrade");
    }
    // One app is open at a time. A few more allow for a connection the phone
    // lost that hasn't been noticed here; the oldest gives way.
    const open = this.ctx.getWebSockets("phone").filter((s) => s.readyState === WebSocket.OPEN);
    const since = (s: WebSocket) => (s.deserializeAttachment() as PhoneSocket | null)?.since ?? 0;
    for (const old of open.sort((a, b) => since(b) - since(a)).slice(MAX_PHONE_SOCKETS - 1)) closeSocket(old, 4409, "replaced by a newer connection");
    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server, ["phone"]);
    server.serializeAttachment({ since: Date.now() } satisfies PhoneSocket);
    // Unpaired or replaced while this was connecting.
    if (!sameHash(tokenHash, (await this.record())?.phoneTokenHash)) closeSocket(server, 4410, "revoked");
    else await this.tellPhones();
    return new Response(null, { status: 101, webSocket: client });
  }

  /**
   * Sends the state to each open app that hasn't had it. One at a time, each
   * reading afresh, so a later one can't be overtaken by an earlier.
   */
  private tellPhones(): Promise<void> {
    if (this.ctx.getWebSockets("phone").length === 0) return Promise.resolve();
    this.telling = this.telling.then(async () => {
      const record = await this.record();
      if (!record) return;
      const state = JSON.stringify(await this.sessionState(record));
      const hash = await sha256Hex(state);
      for (const ws of this.ctx.getWebSockets("phone")) {
        const known = ws.deserializeAttachment() as PhoneSocket | null;
        if (ws.readyState !== WebSocket.OPEN || known?.sent === hash) continue;
        try {
          ws.send(state);
          ws.serializeAttachment({ since: known?.since ?? 0, sent: hash } satisfies PhoneSocket);
        } catch {
          // already closing
        }
      }
    }).catch((e) => console.error(`pairing: couldn't tell the phone: ${(e as Error).message}`));
    return this.telling;
  }

  /** A credential that no longer counts loses its open connections with it. */
  private closePhones(): void {
    for (const ws of this.ctx.getWebSockets("phone")) closeSocket(ws, 4410, "revoked");
  }

  private isPhone(ws: WebSocket): boolean {
    return this.ctx.getTags(ws).includes("phone");
  }

  // MARK: Mac WebSocket

  private async acceptMac(request: Request, record: PairingRecord): Promise<Response> {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      throw new HttpError(400, "invalid_request", "expected a WebSocket upgrade");
    }
    for (const old of this.ctx.getWebSockets("mac")) {
      try {
        old.close(4409, "replaced by a newer connection");
      } catch {
        // already closed
      }
    }
    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server, ["mac"]);
    if (!this.env.PUBLIC_BASE_URL) {
      record.baseURL = new URL(request.url).origin;
      await this.ctx.storage.put("record", record);
    }
    await this.ctx.storage.delete(["macDisconnectedAt", "goodbye", "macAway"]);
    await this.ctx.storage.put("macLastSeenAt", Date.now());
    await this.scheduleAlarm();
    await this.tellPhones();
    console.log(`pairing ${short(record.pairingID)}: Mac connected`);
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, raw: string | ArrayBuffer): Promise<void> {
    if (this.isPhone(ws)) return;
    try {
      await this.macSaid(ws, raw);
    } finally {
      await this.tellPhones();
    }
  }

  private async macSaid(ws: WebSocket, raw: string | ArrayBuffer): Promise<void> {
    let frame: MacFrame;
    try {
      frame = JSON.parse(typeof raw === "string" ? raw : new TextDecoder().decode(raw));
    } catch {
      this.send(ws, { type: "error", error: { code: "invalid_frame", message: "not JSON" } });
      return;
    }
    switch (frame.type) {
      case "hello": {
        if (frame.protocolVersion !== PROTOCOL_VERSION) {
          this.send(ws, { type: "error", error: { code: "unsupported_protocol_version", message: `this relay speaks ${PROTOCOL_VERSION}` } });
          ws.close(4400, "unsupported protocol version");
          return;
        }
        // The Mac app's version, for the phone's "update Second Chair on your
        // Mac" (16 December 2026). Kept while the Mac is away; written only
        // when it changes.
        const version = frame.device?.appVersion;
        if (typeof version === "string" && /^[0-9A-Za-z.+-]{1,32}$/.test(version)
            && version !== (await this.ctx.storage.get<string>("macAppVersion"))) {
          await this.ctx.storage.put("macAppVersion", version);
          // A new version (perhaps the update itself): what the old one's
          // updater found no longer stands, until the new one says.
          await this.ctx.storage.delete("macUpdateAvailable");
        }
        const record = await this.record();
        this.send(ws, { type: "welcome", protocolVersion: PROTOCOL_VERSION });
        if (record?.phone) this.send(ws, { type: "paired", phone: record.phone });
        const now = Date.now();
        for (const claim of Object.values(await this.claims())) {
          if (claim.status === "pending" && claim.expiresAt > now) {
            this.send(ws, { type: "pair-request", request: { claimID: claim.claimID, phone: claim.phone, expiresAt: iso(claim.expiresAt) } });
          }
        }
        return;
      }
      case "state":
        return this.applyState(ws, frame.message);
      case "update-status": {
        // The Mac's updater found a newer Mac app, or none (16 December 2026).
        // Kept for the phone; written only when it changes.
        const available = typeof frame.available === "string" && /^[0-9A-Za-z.+-]{1,32}$/.test(frame.available) ? frame.available : undefined;
        if (available !== (await this.ctx.storage.get<string>("macUpdateAvailable"))) {
          if (available) await this.ctx.storage.put("macUpdateAvailable", available);
          else await this.ctx.storage.delete("macUpdateAvailable");
        }
        return;
      }
      case "ack":
        return this.receiveAck(frame.ack);
      case "goodbye":
        await this.ctx.storage.put("goodbye", true);
        // Why the Mac left, for the phone: asleep (from Mac 0.3.11, 25
        // November 2026) or the app quitting.
        await this.ctx.storage.put("macAway", frame.reason === "sleep" ? "asleep" : "quit");
        await this.markMacAway("goodbye");
        return;
      case "pair-decision":
        return this.decide(String(frame.claimID), frame.approved === true);
      case "hand-back-request":
        return this.handBackRequested(frame.requestID, frame.library, frame.remember);
      case "error":
        // The Mac can't supply artwork it was asked for: stop holding its GETs.
        if (frame.error?.code === "artwork_unavailable" && typeof frame.error.message === "string") {
          this.requested.delete(frame.error.message);
          this.releaseArtworkWaiters(frame.error.message);
        }
        return;
      case "artwork":
        return;
      default:
        // Unknown frame types are ignored (PROTOCOL.md §1).
        return;
    }
  }

  async webSocketClose(ws: WebSocket, code: number): Promise<void> {
    if (this.isPhone(ws)) return;
    const others = this.ctx.getWebSockets("mac").filter((s) => s !== ws && s.readyState === WebSocket.OPEN);
    if (others.length > 0 || code === 4409) return;
    const said = await this.ctx.storage.get<boolean>("goodbye");
    if (said) {
      await this.ctx.storage.delete("goodbye");
    } else {
      await this.ctx.storage.put("macDisconnectedAt", Date.now());
      // Gone without a word: the network, a crash, or a Mac too old to say.
      await this.ctx.storage.put("macAway", "lost");
    }
    await this.ctx.storage.put("macLastSeenAt", Date.now());
    await this.scheduleAlarm(ws);
    console.log(`pairing: Mac disconnected (${code})${said ? " after goodbye" : ""}`);
    await this.tellPhones();
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    await this.webSocketClose(ws, 1006);
  }

  // MARK: Playback and sessions

  private async applyState(ws: WebSocket, message: PlaybackMessage): Promise<void> {
    if (!isPlaybackMessage(message)) {
      this.send(ws, { type: "error", error: { code: "invalid_frame", message: "state.message is not a PlaybackMessage" } });
      return;
    }
    const previous = await this.ctx.storage.get<PlaybackMessage>("playback");
    if (previous && message.revision < previous.revision) return; // stale (PROTOCOL.md §4)
    await this.ctx.storage.put("playback", message);
    // An open app hears now, not after the pushes to Apple below.
    void this.tellPhones();

    await this.askForArtwork(ws, message);

    const state = stateOf(message);
    const session = await this.ctx.storage.get<Session>("session");
    if (!session) {
      await this.startSessionIfPlaying(message);
      return;
    }
    const before = JSON.stringify(session);
    // Stopped, quit or a new listening session: the same session, updated.
    const restarted = state === "playing" && session.pausedSince !== undefined && Date.now() - session.pausedSince >= this.remindAfter;
    session.listeningSessionID = message.listeningSessionID ?? session.listeningSessionID;
    session.pausedSince = state === "playing" ? undefined : (session.pausedSince ?? Date.now());
    if (state === "playing") {
      delete session.keptAliveAt;
      delete session.musicOnPhone;
    }
    if (message.track) session.lastTrack = message.track;
    const wasAway = session.macAway === true;
    delete session.macAway;
    if (JSON.stringify(session) !== before) await this.ctx.storage.put("session", session);
    if (wasAway || message.revision > session.pushedRevision) await this.pushUpdate(session, message);
    // The push can find the player's token dead (iOS dropped the player, as
    // when Apple Music here has had the Lock Screen for hours), which ends the
    // session. On 26 November 2026 the music then started a card for the ended
    // session, and the Mac's next state, a second later, a new session with a
    // second card for the same song. The new session starts now instead, from
    // this state, and later states find it.
    const current = await this.ctx.storage.get<Session>("session");
    if (current?.sessionID !== session.sessionID) {
      if (!current) await this.startSessionIfPlaying(message);
      return;
    }
    const waitingSince = await this.ctx.storage.get<number>("cardWaitsForSong");
    if (restarted) await this.musicStarted(session, message);
    else if (waitingSince !== undefined) {
      // The card waits for the song (see ACTIVITY_SONG_WAIT_MS). It starts once the song is
      // known, or with this state once the wait is over: its timer is lost if the relay restarts.
      if (this.activityContent(session, message).title || Date.now() - waitingSince >= this.songWait) await this.musicStarted(session, message, false);
    } else await this.updateActivity(session, message);
    await this.scheduleAlarm();
  }

  /** No session: one starts when the Mac plays, unless the phone dismissed this listening session. */
  private async startSessionIfPlaying(message: PlaybackMessage): Promise<void> {
    if (stateOf(message) !== "playing") return;
    // A session the phone dismissed stays dismissed for that listening session.
    const dismissed = await this.ctx.storage.get<string>("dismissed");
    if (dismissed && message.listeningSessionID === dismissed) return;
    await this.ctx.storage.delete("dismissed");
    await this.startSession(message);
  }

  /**
   * Music started after a break. The player may have been dismissed, and only
   * opening the app brings it back, so a phone that asked gets a notification.
   * Sent blind: nothing tells the relay whether the player is showing.
   */
  private async remind(): Promise<void> {
    const tokens = await this.tokens();
    const record = await this.record();
    if (!tokens.alert || !record) return;
    const result = await this.pushSender().sendAlert(makeReminder(tokens.alert, record.mac.name));
    console.log(`pairing: reminder → ${result.status}${result.reason ? ` ${result.reason}` : ""}`);
    if (tokenIsDead(result)) {
      delete tokens.alert;
      await this.ctx.storage.put("tokens", tokens);
    }
  }

  /**
   * The Mac quit the companion or stayed disconnected past the grace period.
   * A playing session is pushed as paused at its extrapolated position, so the
   * phone doesn't show music running that may have stopped. Same revision: the
   * phone accepts an equal one, and the Mac's next state is pushed regardless.
   */
  private async markMacAway(reason: string): Promise<void> {
    const session = await this.ctx.storage.get<Session>("session");
    const playback = await this.ctx.storage.get<PlaybackMessage>("playback");
    if (!session || session.macAway) return;
    session.macAway = true;
    await this.ctx.storage.put("session", session);
    console.log(`session ${short(session.sessionID)}: Mac away (${reason})`);
    if (!playback || stateOf(playback) !== "playing") return;
    const now = Date.now();
    const ran = Math.max(0, (now - Date.parse(playback.capturedAt)) / 1000);
    const duration = playback.track?.duration;
    const elapsed = playback.elapsedTime + (Number.isFinite(ran) ? ran : 0);
    const paused: PlaybackMessage = {
      ...playback,
      state: "paused",
      isPlaying: false,
      elapsedTime: duration && duration > 0 ? Math.min(elapsed, duration) : elapsed,
      capturedAt: new Date(now).toISOString(),
    };
    await this.ctx.storage.put("playback", paused);
    session.pausedSince = now;
    await this.ctx.storage.put("session", session);
    await this.pushUpdate(session, paused);
  }

  /**
   * The phone asks for the card now (Player Display set to Live Activity, and
   * the app opened or switched with none showing). `fresh` also starts a new
   * Now Playing session by push: the app has just ended its own so it stops
   * showing, and a pushed one stays hidden while still waking the Now Playing
   * extension, which caches the artwork the card draws.
   */
  private async phoneAsksForActivity(request: Request): Promise<Response> {
    const body = await readJSON<{ fresh?: boolean; local?: boolean }>(request);
    const playback = await this.ctx.storage.get<PlaybackMessage>("playback");
    if (!playback?.track) throw new HttpError(409, "nothing_playing");
    if (!body?.local && !(await this.tokens()).activityStart) throw new HttpError(409, "no_activity_token");
    // No session: the Mac has been stopped or paused too long, so there's nothing to show.
    let session = await this.ctx.storage.get<Session>("session");
    if (!session) throw new HttpError(409, "nothing_playing");
    // A new session ID: the same one, push-started again, came back on screen
    // beside the card (iOS remembered it as the player it showed; 24 November
    // 2026). The app waits for the new ID before it shows Now Playing again.
    if (body?.fresh) {
      await this.endSession("phone_display_mode");
      session = await this.startSession(playback, false);
    }
    if (body?.local) return json(200, await this.grantLocalActivity(session, playback));
    if (!(await this.startActivity(session, playback))) throw new HttpError(502, "activity_refused");
    return empty();
  }

  /**
   * `local`: the app is open and starts the card itself, which costs none of
   * iOS's hourly ActivityKit push budget. On 24 November 2026, after about 17
   * pushed starts in an hour, iOS stopped showing new ones though APNs took
   * every push. The relay records the card as its own, then the app sends its
   * token (PUT /v1/tokens/activity) and the relay updates it as usual.
   */
  private async grantLocalActivity(session: Session, playback: PlaybackMessage) {
    const record = (await this.record())!;
    await this.endActivity("replaced");
    const content = this.activityContent(session, playback);
    const activityID = crypto.randomUUID();
    const activity: ActivityRecord = { activityID, startedAt: Date.now(), shown: this.shownOf(content), content, delivered: JSON.stringify(content) };
    await this.ctx.storage.put("activity", activity);
    console.log(`activity ${short(activityID)}: started by the phone`);
    return { attributes: { activityID, macName: record.mac.name }, content };
  }

  /** `announce`: try the card, or the reminder, as for music starting. */
  private async startSession(message: PlaybackMessage, announce = true): Promise<Session> {
    const session: Session = {
      sessionID: crypto.randomUUID(),
      listeningSessionID: message.listeningSessionID,
      startedAt: Date.now(),
      pushedRevision: message.revision,
    };
    if (message.track) session.lastTrack = message.track;
    await this.ctx.storage.put("session", session);
    console.log(`session ${short(session.sessionID)}: started`);
    const tokens = await this.tokens();
    if (tokens.start) {
      await this.push("start", tokens.start, await this.attributes(session, message));
    } else {
      console.log(`session ${short(session.sessionID)}: no push-to-start token; the phone must foreground to see it`);
    }
    // A session started by push stays hidden until the app is opened.
    if (announce) await this.musicStarted(session, message);
    await this.scheduleAlarm();
    return session;
  }

  private async pushUpdate(session: Session, message: PlaybackMessage): Promise<void> {
    const tokens = await this.tokens();
    const token = tokens.session?.sessionID === session.sessionID ? tokens.session.token : undefined;
    if (!token) return; // sent when the extension registers its token
    const attributes = await this.attributes(session, message);
    const ok = await this.push("update", token, attributes);
    if (ok) {
      session.pushedRevision = message.revision;
      if (session.pausedSince !== undefined) session.keptAliveAt = Date.now();
      const artwork = attributes.track?.artworkID || undefined;
      const newArtwork = artwork !== undefined && artwork !== session.pushedArtworkID;
      session.pushedArtworkID = artwork;
      await this.ctx.storage.put("session", session);
      if (newArtwork) void this.followUp(session.sessionID, message.revision, token, attributes);
    }
  }

  /** The same update again, unless something newer has gone out since. */
  private async followUp(sessionID: string, revision: number, token: string, attributes: NowPlayingAttributes): Promise<void> {
    await new Promise((resolve) => setTimeout(resolve, Number(this.env.ARTWORK_FOLLOW_UP_MS ?? ARTWORK_FOLLOW_UP_MS)));
    const session = await this.ctx.storage.get<Session>("session");
    const tokens = await this.tokens();
    if (session?.sessionID !== sessionID || session.pushedRevision !== revision || tokens.session?.token !== token) return;
    await this.push("update", token, attributes);
  }

  async endSession(reason: string): Promise<void> {
    const session = await this.ctx.storage.get<Session>("session");
    if (!session) return;
    await this.ctx.storage.delete("session");
    const tokens = await this.tokens();
    if (tokens.session?.sessionID === session.sessionID) {
      const token = tokens.session.token;
      delete tokens.session;
      await this.ctx.storage.put("tokens", tokens);
      await this.push("end", token, { id: session.sessionID } as NowPlayingAttributes);
    }
    await this.endActivity(`session ${reason}`);
    console.log(`session ${short(session.sessionID)}: ended (${reason})`);
    await this.scheduleAlarm();
  }

  private async attributes(session: Session, message: PlaybackMessage): Promise<NowPlayingAttributes> {
    const record = (await this.record())!;
    const track = message.track ?? session.lastTrack;
    let artworkURL: string | undefined;
    if (track?.artworkID && ARTWORK_ID.test(track.artworkID)) {
      const base = this.env.PUBLIC_BASE_URL ?? record.baseURL ?? "";
      const sig = await sign(record.artworkKey, track.artworkID);
      artworkURL = `${base}/v1/artwork/${record.pairingID}/${track.artworkID}?sig=${sig}`;
    }
    return {
      id: session.sessionID,
      macName: record.mac.name,
      revision: message.revision,
      isPlaying: stateOf(message) === "playing",
      elapsedTime: message.elapsedTime,
      timestamp: message.capturedAt,
      track: track
        ? {
            id: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration,
            artworkID: track.artworkID ?? "",
            ...(artworkURL ? { artworkURL } : {}),
          }
        : undefined,
      canGoNext: message.canGoNext,
      canGoPrevious: message.canGoPrevious,
      ...(typeof message.volume === "number" ? { volume: message.volume } : {}),
    };
  }

  private async sessionState(record: PairingRecord) {
    const session = await this.ctx.storage.get<Session>("session");
    const playback = await this.ctx.storage.get<PlaybackMessage>("playback");
    const macConnected = this.macSocket() !== undefined;
    const macAway = await this.ctx.storage.get<MacAway>("macAway");
    const macAppVersion = await this.ctx.storage.get<string>("macAppVersion");
    const macUpdateAvailable = await this.ctx.storage.get<string>("macUpdateAvailable");
    return {
      ...(session ? { sessionID: session.sessionID } : {}),
      mac: { id: record.mac.id, name: record.mac.name },
      macConnected,
      // Why the Mac isn't connected: "asleep", "quit" or "lost". Absent while connected.
      ...(!macConnected && macAway ? { macAway } : {}),
      // The Mac app's version from its last hello (16 December 2026).
      ...(macAppVersion ? { macAppVersion } : {}),
      // A newer Mac app its own updater found (16 December 2026).
      ...(macUpdateAvailable ? { macUpdateAvailable } : {}),
      ...(playback ? { playback } : {}),
      ...(session && playback ? { attributes: await this.attributes(session, playback) } : {}),
    };
  }

  // MARK: Commands

  private async command(request: Request): Promise<Response> {
    const body = await readJSON<{ command?: RemoteCommand; sessionID?: string }>(request);
    if (!isCommand(body?.command)) throw new HttpError(400, "invalid_request", "command must have a UUID id and a kind");
    const command = body.command;
    const key = request.headers.get("Idempotency-Key");
    if (!key || key.toLowerCase() !== command.id.toLowerCase()) {
      throw new HttpError(400, "invalid_request", "Idempotency-Key must equal command.id");
    }
    const id = command.id.toLowerCase();

    const stored = await this.storedAck(id);
    if (stored) return json(200, { ack: stored });
    const inflight = this.waiters.get(id);
    if (inflight) return this.awaitAck(inflight.promise);

    // A command that names a session (the Lock Screen's always do) must name
    // the current one, so a stale Lock Screen can't act on a newer session. One
    // that names none comes from the app or a Shortcuts action, which read the
    // Mac's state just before: it goes to the Mac with or without a session.
    // Continue from iPhone failed once the session had ended overnight while
    // the phone had the music (16 Nov 2026).
    if (body.sessionID !== undefined && typeof body.sessionID !== "string") {
      throw new HttpError(400, "invalid_request", "sessionID must be a string");
    }
    const session = await this.ctx.storage.get<Session>("session");
    if (body.sessionID !== undefined) {
      if (!session) throw new HttpError(409, "no_session", "there is no current session");
      if (body.sessionID !== session.sessionID) throw new HttpError(409, "session_mismatch", "the command names an earlier session");
    }

    const mac = this.macSocket();
    if (!mac) throw new HttpError(504, "mac_unreachable", "the Mac is not connected");

    // Apple Music on the phone takes over the song: the keep-alive stays out of
    // its way, so Second Chair isn't pushed in front of it (23 November 2026).
    if (command.reason === "continue_on_phone" && session && !session.musicOnPhone) {
      session.musicOnPhone = true;
      await this.ctx.storage.put("session", session);
      await this.scheduleAlarm();
    }

    let resolve!: (ack: CommandAck) => void;
    const promise = new Promise<CommandAck>((r) => (resolve = r));
    // For a Mac that never answers. Cleared by its answer: a timer pending keeps
    // this object from hibernating, and each command was charged as 30 s of it.
    this.waiters.set(id, { promise, resolve, forget: setTimeout(() => this.waiters.delete(id), 30_000) });
    this.send(mac, { type: "command", command });
    console.log(`${session ? `session ${short(session.sessionID)}` : "no session"}: command ${command.kind} sent to the Mac${body.sessionID === undefined ? " (no session named)" : ""}`);
    return this.awaitAck(promise);
  }

  private async awaitAck(promise: Promise<CommandAck>): Promise<Response> {
    let timer: number | undefined;
    const timeout = new Promise<null>((r) => (timer = setTimeout(() => r(null), this.ackTimeout)));
    const ack = await Promise.race([promise, timeout]);
    if (timer !== undefined) clearTimeout(timer);
    if (!ack) throw new HttpError(504, "mac_unreachable", `no acknowledgement within ${this.ackTimeout} ms`);
    return json(200, { ack });
  }

  private async receiveAck(ack: CommandAck): Promise<void> {
    if (!isAck(ack)) return;
    const id = ack.commandID.toLowerCase();
    const acks = (await this.ctx.storage.get<[string, CommandAck][]>("acks")) ?? [];
    if (!acks.some(([k]) => k === id)) {
      acks.push([id, ack]);
      await this.ctx.storage.put("acks", acks.slice(-ACKS_KEEP));
    }
    const waiter = this.waiters.get(id);
    if (waiter) {
      clearTimeout(waiter.forget);
      waiter.resolve(ack);
      this.waiters.delete(id);
    }
    console.log(`command ${short(id)}: ${ack.accepted ? "accepted" : `rejected (${ack.error?.code ?? "?"})`}`);
  }

  private async storedAck(id: string): Promise<CommandAck | undefined> {
    const acks = (await this.ctx.storage.get<[string, CommandAck][]>("acks")) ?? [];
    return acks.find(([k]) => k === id)?.[1];
  }

  // MARK: Live Activity (experiment, 23 November 2026)

  /**
   * Music started after a break, or for the first time: iOS has probably
   * given the Lock Screen to Apple Music, and only the open app gets the
   * player back. A phone that asked for it gets the Live Activity card, which
   * iOS shows without the app; otherwise (or if the start is refused) the
   * reminder, as before.
   */
  private async musicStarted(session: Session, message: PlaybackMessage, waitForSong = true): Promise<void> {
    // One card for one start: a card started this recently is kept, and told
    // about the change, rather than replaced. Its token may not be here yet,
    // so it couldn't be ended, and two stayed up for one song (26 November
    // 2026). The phone asking for a card still replaces it.
    const recent = await this.ctx.storage.get<ActivityRecord>("activity");
    if (recent && Date.now() - recent.startedAt < ACTIVITY_START_GAP_MS) {
      console.log(`activity ${short(recent.activityID)}: started ${Math.round((Date.now() - recent.startedAt) / 1000)} s ago, so kept`);
      await this.updateActivity(session, message);
      return;
    }
    if (waitForSong && !this.activityContent(session, message).title && (await this.tokens()).activityStart) {
      if (!(await this.ctx.storage.get<number>("cardWaitsForSong"))) {
        await this.ctx.storage.put("cardWaitsForSong", Date.now());
        console.log(`session ${short(session.sessionID)}: playing before the Mac said which song, so the card waits for it`);
        void this.startCardAfterWait();
      }
      return;
    }
    await this.ctx.storage.delete("cardWaitsForSong");
    if (await this.startActivity(session, message)) return;
    await this.remind();
  }

  /** A card still waiting for the song when the wait is over starts with what there is; see ACTIVITY_SONG_WAIT_MS. */
  private async startCardAfterWait(): Promise<void> {
    await new Promise((resolve) => setTimeout(resolve, this.songWait));
    if (!(await this.ctx.storage.get<number>("cardWaitsForSong"))) return;
    const session = await this.ctx.storage.get<Session>("session");
    const playback = await this.ctx.storage.get<PlaybackMessage>("playback");
    if (!session || !playback) {
      await this.ctx.storage.delete("cardWaitsForSong");
      return;
    }
    await this.musicStarted(session, playback, false);
  }

  /** A fresh card each time, even if one is still up: a card swiped away can't be told from one showing. */
  private async startActivity(session: Session, message: PlaybackMessage): Promise<boolean> {
    const tokens = await this.tokens();
    const record = await this.record();
    if (!tokens.activityStart || !record) return false;
    await this.endActivity("replaced");
    const content = this.activityContent(session, message);
    const activityID = crypto.randomUUID();
    const sender = this.pushSender();
    // A channel of its own, so no token is needed (see ActivityChannel).
    // Refused, as without the broadcast capability, the card waits for the
    // phone's token as before.
    let channel = await this.makeChannel(sender, await sender.activityEnvironment(), activityID);
    // Recorded before the push: iOS can start the card, and the phone send
    // its token, before APNs answers, and a token for a card the relay
    // doesn't know is refused (409 activity_mismatch), which the phone takes
    // to mean the card isn't the relay's (26 November 2026).
    const activity: ActivityRecord = { activityID, startedAt: Date.now(), shown: this.shownOf(content), content, delivered: JSON.stringify(content), channel };
    await this.ctx.storage.put("activity", activity);
    const attributes = { activityID, macName: record.mac.name };
    // On a channel, the start goes only to the channel's environment: delivered
    // in the other, it would name a channel that card can't listen on.
    let result = await sender.sendActivity(makeActivityStart(tokens.activityStart, attributes, content, channel?.id), channel?.environment);
    if (channel && result.status === 400 && result.reason === "BadDeviceToken") {
      const other: APNsEnvironment = channel.environment === "production" ? "development" : "production";
      await this.dropChannel(sender, channel);
      channel = await this.makeChannel(sender, other, activityID);
      const current = await this.ctx.storage.get<ActivityRecord>("activity");
      if (current?.activityID === activityID) await this.ctx.storage.put("activity", { ...current, channel });
      result = await sender.sendActivity(makeActivityStart(tokens.activityStart, attributes, content, channel?.id), channel?.environment);
      if (channel && result.status >= 200 && result.status < 300) await sender.learnActivityEnvironment(other);
    }
    console.log(`activity ${short(activityID)}: start push${channel ? " on a channel" : ""} → ${result.status}${result.reason ? ` ${result.reason}` : ""}`);
    if (tokenIsDead(result)) {
      const now = await this.tokens();
      delete now.activityStart;
      await this.ctx.storage.put("tokens", now);
    }
    if (result.status < 200 || result.status >= 300) {
      if ((await this.ctx.storage.get<ActivityRecord>("activity"))?.activityID === activityID) await this.forgetActivity(activityID);
      else if (channel) await this.dropChannel(sender, channel);
      return false;
    }
    // A change that arrived while the channel was being made (before the card
    // was recorded) or while the start push was out (before the card listened)
    // may not be on the card, so it's sent what it should show now.
    const current = await this.ctx.storage.get<ActivityRecord>("activity");
    const latestSession = await this.ctx.storage.get<Session>("session");
    const latest = await this.ctx.storage.get<PlaybackMessage>("playback");
    if (current?.channel && current.activityID === activityID && latestSession && latest) {
      const now = this.activityContent(latestSession, latest);
      if (JSON.stringify(now) !== JSON.stringify(content)) {
        await this.ctx.storage.put("activity", { ...current, content: now, shown: this.shownOf(now) });
        await this.sendActivityUpdate({ ...current, content: now, shown: this.shownOf(now) }, 10, "catch-up");
      }
    }
    if (channel) void this.repeatAfterStart(activityID, content);
    return true;
  }

  /** What the card was sent since its start, again, once it surely listens on its channel; see ACTIVITY_SETTLE_MS. */
  private async repeatAfterStart(activityID: string, started: ActivityContent): Promise<void> {
    await new Promise((resolve) => setTimeout(resolve, Number(this.env.ACTIVITY_SETTLE_MS ?? ACTIVITY_SETTLE_MS)));
    const current = await this.ctx.storage.get<ActivityRecord>("activity");
    if (current?.activityID !== activityID || !current.channel) return;
    if (JSON.stringify(current.content) === JSON.stringify(started)) return;
    await this.sendActivityUpdate(current, 10, "again, after the start");
  }

  /** A channel for one card, or undefined when APNs refuses or can't be reached; see ActivityChannel. */
  private async makeChannel(sender: PushSender, environment: APNsEnvironment, activityID: string): Promise<ActivityChannel | undefined> {
    const made: ChannelResult = await sender.createChannel(environment).catch((error: unknown) => ({ status: 0, reason: String(error) }));
    if (!made.channel) console.log(`activity ${short(activityID)}: no channel (${made.status}${made.reason ? ` ${made.reason}` : ""}), so the card needs the phone's token`);
    return made.channel;
  }

  /** Messages already on a deleted channel may still arrive (Apple); nothing new goes there. */
  private async dropChannel(sender: PushSender, channel: ActivityChannel): Promise<void> {
    const result: PushResult = await sender.deleteChannel(channel).catch((error: unknown) => ({ status: 0, reason: String(error) }));
    if (result.status < 200 || result.status >= 300) console.log(`channel ${channel.id.slice(0, 8)}: delete → ${result.status}${result.reason ? ` ${result.reason}` : ""}`);
  }

  /** Tells the card about a change it would show: another song, play or pause, or the artwork. */
  private async updateActivity(session: Session, message: PlaybackMessage): Promise<void> {
    const activity = await this.ctx.storage.get<ActivityRecord>("activity");
    if (!activity) return;
    const content = this.activityContent(session, message);
    const shown = this.shownOf(content);
    const visible = shown.trackID !== activity.shown.trackID || shown.isPlaying !== activity.shown.isPlaying;
    if (!visible && shown.artworkID === activity.shown.artworkID) return;
    activity.content = content;
    activity.shown = shown;
    await this.ctx.storage.put("activity", activity);
    // Artwork alone isn't worth iOS's update budget; the rest is what the person is looking at.
    const sentAt = Date.now();
    await this.sendActivityUpdate(activity, visible ? 10 : 5);
    if (!visible && shown.artworkID) void this.repeatArtworkUpdate(shown.artworkID, sentAt);
  }

  /** The update that brought this artwork, again, unless the phone has downloaded it since; see ARTWORK_REPEAT_MS. */
  private async repeatArtworkUpdate(artworkID: string, sentAt: number): Promise<void> {
    await new Promise((resolve) => setTimeout(resolve, Number(this.env.ARTWORK_REPEAT_MS ?? ARTWORK_REPEAT_MS)));
    const followUp = this.downloadFollowUp;
    if (followUp?.artworkID === artworkID && followUp.startedAt >= sentAt) return;
    await this.refreshActivityArtwork(artworkID, "again, no download");
  }

  /** The card's update again, if it still shows this artwork: once the phone has downloaded it, or when it didn't need to. */
  private async refreshActivityArtwork(artworkID: string, why: string): Promise<void> {
    const activity = await this.ctx.storage.get<ActivityRecord>("activity");
    if (activity?.content.artworkID !== artworkID) return;
    await this.sendActivityUpdate(activity, 5, why);
  }

  private async sendActivityUpdate(activity: ActivityRecord, priority: 5 | 10, why?: string): Promise<void> {
    const note = `(${priority}${why ? `, ${why}` : ""})`;
    let result: PushResult;
    if (activity.channel) {
      result = await this.pushSender().sendToChannel(activity.channel, makeActivityUpdate("", activity.activityID, activity.content, priority));
      console.log(`activity ${short(activity.activityID)}: channel update push ${note} → ${result.status}${result.reason ? ` ${result.reason}` : ""}`);
    } else {
      const tokens = await this.tokens();
      if (tokens.activity?.activityID !== activity.activityID) return; // sent when the phone registers its token
      result = await this.pushSender().sendActivity(makeActivityUpdate(tokens.activity.token, activity.activityID, activity.content, priority));
      console.log(`activity ${short(activity.activityID)}: update push ${note} → ${result.status}${result.reason ? ` ${result.reason}` : ""}`);
      if (tokenIsDead(result)) return this.forgetActivity(activity.activityID);
    }
    if (result.status >= 200 && result.status < 300) {
      // Only what was delivered: a newer change stored meanwhile stays.
      const current = await this.ctx.storage.get<ActivityRecord>("activity");
      if (current?.activityID === activity.activityID) await this.ctx.storage.put("activity", { ...current, delivered: JSON.stringify(activity.content) });
    }
  }

  /** Ends the card, on its channel or to its token if the relay has one, and forgets it. */
  private async endActivity(reason: string): Promise<void> {
    const activity = await this.ctx.storage.get<ActivityRecord>("activity");
    if (!activity) return;
    if (activity.channel) {
      const result = await this.pushSender().sendToChannel(activity.channel, makeActivityEnd("", activity.activityID, activity.content));
      console.log(`activity ${short(activity.activityID)}: channel end push (${reason}) → ${result.status}`);
    } else {
      const tokens = await this.tokens();
      if (tokens.activity?.activityID === activity.activityID) {
        const result = await this.pushSender().sendActivity(makeActivityEnd(tokens.activity.token, activity.activityID, activity.content));
        console.log(`activity ${short(activity.activityID)}: end push (${reason}) → ${result.status}`);
      }
    }
    await this.forgetActivity(activity.activityID);
  }

  private async forgetActivity(activityID: string): Promise<void> {
    const activity = await this.ctx.storage.get<ActivityRecord>("activity");
    if (activity?.activityID === activityID) {
      await this.ctx.storage.delete("activity");
      if (activity.channel) await this.dropChannel(this.pushSender(), activity.channel);
    }
    const tokens = await this.tokens();
    if (tokens.activity?.activityID === activityID) {
      delete tokens.activity;
      await this.ctx.storage.put("tokens", tokens);
    }
  }

  private activityContent(session: Session, message: PlaybackMessage): ActivityContent {
    const track = message.track ?? session.lastTrack;
    return {
      title: track?.title ?? "",
      artist: track?.artist ?? "",
      album: track?.album ?? "",
      artworkID: track?.artworkID && ARTWORK_ID.test(track.artworkID) ? track.artworkID : "",
      isPlaying: stateOf(message) === "playing",
      elapsed: message.elapsedTime,
      capturedAt: Date.parse(message.capturedAt) / 1000 || Date.now() / 1000,
      duration: track?.duration ?? 0,
      canGoNext: message.canGoNext,
    };
  }

  private shownOf(content: ActivityContent): ActivityRecord["shown"] {
    return { trackID: content.title ? `${content.title}\u0000${content.artist}` : undefined, isPlaying: content.isPlaying, artworkID: content.artworkID || undefined };
  }

  private async putActivityStartToken(request: Request): Promise<Response> {
    const body = await readJSON<{ token?: string }>(request);
    if (!body?.token || !HEX_TOKEN.test(body.token)) throw new HttpError(400, "invalid_request", "token must be hex");
    const tokens = await this.tokens();
    tokens.activityStart = body.token.toLowerCase();
    await this.ctx.storage.put("tokens", tokens);
    return empty();
  }

  /** The phone turned the card off. */
  private async deleteActivityStartToken(): Promise<Response> {
    const tokens = await this.tokens();
    if (tokens.activityStart) {
      delete tokens.activityStart;
      await this.ctx.storage.put("tokens", tokens);
    }
    return empty();
  }

  /** The card the relay started, with its update token from iOS. Catches up on what changed since the start. */
  private async putActivityToken(request: Request): Promise<Response> {
    const body = await readJSON<{ activityID?: string; token?: string }>(request);
    if (!body?.activityID || !body.token || !HEX_TOKEN.test(body.token)) {
      throw new HttpError(400, "invalid_request", "activityID and a hex token are required");
    }
    const activity = await this.ctx.storage.get<ActivityRecord>("activity");
    if (!activity || activity.activityID !== body.activityID) throw new HttpError(409, "activity_mismatch");
    const tokens = await this.tokens();
    tokens.activity = { activityID: activity.activityID, token: body.token.toLowerCase() };
    await this.ctx.storage.put("tokens", tokens);
    const session = await this.ctx.storage.get<Session>("session");
    const playback = await this.ctx.storage.get<PlaybackMessage>("playback");
    if (session && playback) {
      activity.content = this.activityContent(session, playback);
      activity.shown = this.shownOf(activity.content);
      await this.ctx.storage.put("activity", activity);
    }
    // Anything that changed between the start push and now, the card hasn't seen.
    if (activity.delivered !== JSON.stringify(activity.content)) await this.sendActivityUpdate(activity, 10);
    return empty();
  }

  /** The phone ended or lost the card (opened the app, swiped it away, or iOS ended it). */
  private async deleteActivityToken(activityID: string): Promise<Response> {
    await this.forgetActivity(activityID);
    return empty();
  }

  // MARK: Push tokens

  private async putStartToken(request: Request): Promise<Response> {
    const body = await readJSON<{ token?: string }>(request);
    if (!body?.token || !HEX_TOKEN.test(body.token)) throw new HttpError(400, "invalid_request", "token must be hex");
    const tokens = await this.tokens();
    tokens.start = body.token.toLowerCase();
    await this.ctx.storage.put("tokens", tokens);
    return empty();
  }

  /** The phone turned reminders on; its ordinary APNs device token. */
  private async putAlertToken(request: Request): Promise<Response> {
    const body = await readJSON<{ token?: string }>(request);
    if (!body?.token || !HEX_TOKEN.test(body.token)) throw new HttpError(400, "invalid_request", "token must be hex");
    const tokens = await this.tokens();
    tokens.alert = body.token.toLowerCase();
    await this.ctx.storage.put("tokens", tokens);
    return empty();
  }

  /** The app's device token, for Continue from iPhone; sent whatever the reminder setting. */
  private async putDeviceToken(request: Request): Promise<Response> {
    const body = await readJSON<{ token?: string }>(request);
    if (!body?.token || !HEX_TOKEN.test(body.token)) throw new HttpError(400, "invalid_request", "token must be hex");
    const tokens = await this.tokens();
    tokens.device = body.token.toLowerCase();
    await this.ctx.storage.put("tokens", tokens);
    return empty();
  }

  private async deleteAlertToken(): Promise<Response> {
    const tokens = await this.tokens();
    if (tokens.alert) {
      delete tokens.alert;
      await this.ctx.storage.put("tokens", tokens);
    }
    return empty();
  }

  private async putSessionToken(request: Request, record: PairingRecord): Promise<Response> {
    const body = await readJSON<{ sessionID?: string; token?: string }>(request);
    if (!body?.sessionID || !body.token || !HEX_TOKEN.test(body.token)) {
      throw new HttpError(400, "invalid_request", "sessionID and a hex token are required");
    }
    const session = await this.ctx.storage.get<Session>("session");
    if (!session || session.sessionID !== body.sessionID) throw new HttpError(409, "session_mismatch");
    const tokens = await this.tokens();
    tokens.session = { sessionID: session.sessionID, token: body.token.toLowerCase() };
    await this.ctx.storage.put("tokens", tokens);
    // The ordering problem in relay design §6: catch up on what was held back.
    const playback = await this.ctx.storage.get<PlaybackMessage>("playback");
    if (playback && playback.revision > session.pushedRevision) await this.pushUpdate(session, playback);
    void record;
    return empty();
  }

  private async deleteSessionToken(sessionID: string): Promise<Response> {
    const tokens = await this.tokens();
    if (tokens.session?.sessionID === sessionID) {
      delete tokens.session;
      await this.ctx.storage.put("tokens", tokens);
    }
    return empty();
  }

  private async phoneEndsSession(request: Request): Promise<Response> {
    const body = await readJSON<{ sessionID?: string }>(request);
    const session = await this.ctx.storage.get<Session>("session");
    if (!session) throw new HttpError(409, "no_session");
    if (body?.sessionID !== session.sessionID) throw new HttpError(409, "session_mismatch");
    if (session.listeningSessionID) await this.ctx.storage.put("dismissed", session.listeningSessionID);
    await this.endSession("phone");
    return empty();
  }

  /** Sends one push and drops tokens APNs says are dead. True on success. */
  private async push(event: PushEvent, token: string, attributes: NowPlayingAttributes): Promise<boolean> {
    const push = makePush(event, token, attributes);
    const result = await this.pushSender().send(push);
    console.log(`session ${short(push.sessionID)}: ${event} push → ${result.status}${result.reason ? ` ${result.reason}` : ""}`);
    if (tokenIsDead(result)) {
      const tokens = await this.tokens();
      if (tokens.start === token) delete tokens.start;
      const wasSession = tokens.session?.token === token;
      if (wasSession) delete tokens.session;
      await this.ctx.storage.put("tokens", tokens);
      if (wasSession && event !== "end") await this.endSession("push_token_invalid");
    }
    return result.status >= 200 && result.status < 300;
  }

  private pushSender(): PushSender {
    const env = this.env;
    if (env.PUSH_MODE === "apns" && env.APNS_KEY_P8 && env.APNS_KEY_ID && env.APNS_TEAM_ID) {
      this.apns ??= new APNsPushSender(
        {
          keyP8: env.APNS_KEY_P8,
          keyID: env.APNS_KEY_ID,
          teamID: env.APNS_TEAM_ID,
          topic: env.APNS_TOPIC ?? "com.alistairmerritt.MusicStandBy.push-type.nowplaying",
          appTopic: env.APNS_APP_TOPIC,
          environment: env.APNS_ENVIRONMENT === "production" ? "production" : "development",
        },
        undefined,
        {
          // The directory's, asked for when this room's copy is due.
          get: async () => {
            const held = await this.ctx.storage.get<ProviderToken>("apnsShared");
            if (isUsable(held, { keyID: env.APNS_KEY_ID!, teamID: env.APNS_TEAM_ID! })) return held;
            try {
              const token = await directory(env).pushToken();
              if (token) await this.ctx.storage.put("apnsShared", token);
              // This room's own, from before it was shared.
              await this.ctx.storage.delete("apnsProviderToken");
              return token;
            } catch (e) {
              console.error(`push: the directory gave no token (${(e as Error).message}); signing one here`);
              return undefined;
            }
          },
          put: (token) => (token ? this.ctx.storage.put("apnsShared", token) : this.ctx.storage.delete("apnsShared").then(() => {})),
        },
        {
          get: () => this.ctx.storage.get<APNsEnvironment>("apnsEnvironment"),
          put: (environment) => this.ctx.storage.put("apnsEnvironment", environment),
        },
        this.activityEnvironments(),
      );
      return this.apns;
    }
    return new MockPushSender(async (push) => {
      const pushes = (await this.ctx.storage.get<RecordedPush[]>("pushes")) ?? [];
      const at = iso(Date.now());
      if ("operation" in push) {
        // Tests can have APNs refuse channels, as it does for an app without the broadcast capability.
        const refused = push.operation === "create" && (await this.ctx.storage.get<boolean>("mockChannelsRefused")) === true;
        // And slow, so a test can change the song while a card's channel is being made.
        const slow = push.operation === "create" ? await this.ctx.storage.get<number>("mockChannelDelayMs") : undefined;
        if (slow) await new Promise((resolve) => setTimeout(resolve, slow));
        const status = refused ? 403 : push.operation === "create" ? 201 : 204;
        pushes.push({ at, event: `channel-${push.operation}`, sessionID: "", status, channel: push.channel.id, environment: push.channel.environment });
        await this.ctx.storage.put("pushes", pushes.slice(-PUSHES_KEEP));
        return refused ? { status, reason: "Forbidden" } : undefined;
      }
      // Tests list tokens APNs should call dead, as it does for a player iOS has dropped.
      const dead = ((await this.ctx.storage.get<string[]>("mockDeadTokens")) ?? []).includes(push.token);
      // Tests can say which environment the phone's build uses: a push sent only to the other is refused, as APNs does.
      const phoneEnvironment = await this.ctx.storage.get<APNsEnvironment>("mockPhoneEnvironment");
      const sentTo = "environment" in push ? push.environment : undefined;
      const wrongEnvironment = sentTo !== undefined && phoneEnvironment !== undefined && sentTo !== phoneEnvironment;
      const status = dead ? 410 : wrongEnvironment ? 400 : 200;
      let knownToRelay: boolean | undefined;
      if ("activityID" in push && push.event === "start") {
        knownToRelay = (await this.ctx.storage.get<ActivityRecord>("activity"))?.activityID === push.activityID;
      }
      pushes.push(
        "activityID" in push
          ? { at, event: `activity-${push.event}`, sessionID: push.activityID, status, payload: push.payload, priority: push.priority, knownToRelay, channel: push.channel?.id, environment: sentTo }
          : "collapseID" in push
          ? { at, event: push.collapseID === REMINDER_ID ? "reminder" : "hand-back-alert", sessionID: "", status, payload: push.payload, collapseID: push.collapseID }
          : "event" in push
            ? { at, event: push.event, sessionID: push.sessionID, status, payload: push.payload }
            : { at, event: "hand-back", sessionID: "", status, payload: push.payload },
      );
      await this.ctx.storage.put("pushes", pushes.slice(-PUSHES_KEEP));
      return dead ? { status: 410, reason: "Unregistered" } : wrongEnvironment ? { status: 400, reason: "BadDeviceToken" } : undefined;
    }, this.activityEnvironments());
  }

  /** The environment the pairing's cards turned out to use; see ActivityChannel. */
  private activityEnvironments() {
    return {
      get: () => this.ctx.storage.get<APNsEnvironment>("apnsActivityEnvironment"),
      put: (environment: APNsEnvironment) => this.ctx.storage.put("apnsActivityEnvironment", environment),
    };
  }

  // MARK: Artwork

  /** Asks for the song's cover once, and only when there's a phone to show it on. */
  private async askForArtwork(ws: WebSocket, message: PlaybackMessage): Promise<void> {
    const art = message.track?.artworkID;
    if (!art || !ARTWORK_ID.test(art) || this.requested.has(art) || (await this.ctx.storage.get(`art:${art}`))) return;
    if (!(await this.record())?.phone) return;
    this.requested.set(art, Date.now());
    this.send(ws, { type: "artwork-request", artworkID: art });
  }

  private async putArtwork(request: Request, artworkID: string): Promise<Response> {
    const contentType = (request.headers.get("Content-Type") ?? "").split(";")[0].trim().toLowerCase();
    if (contentType !== "image/jpeg" && contentType !== "image/png") {
      throw new HttpError(400, "invalid_request", "Content-Type must be image/jpeg or image/png");
    }
    if (Number(request.headers.get("Content-Length") ?? "0") > ARTWORK_MAX_BYTES) throw new HttpError(413, "payload_too_large");
    const data = await request.arrayBuffer();
    if (data.byteLength > ARTWORK_MAX_BYTES) throw new HttpError(413, "payload_too_large");
    const bytes = new Uint8Array(data);
    const isPNG = bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47;
    const isJPEG = bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff;
    if ((contentType === "image/png" && !isPNG) || (contentType === "image/jpeg" && !isJPEG)) {
      throw new HttpError(400, "invalid_request", "the bytes are not that image type");
    }
    await this.ctx.storage.put(`art:${artworkID}`, { contentType, data } satisfies StoredArtwork);
    const index = ((await this.ctx.storage.get<string[]>("artIndex")) ?? []).filter((id) => id !== artworkID);
    index.push(artworkID);
    while (index.length > ARTWORK_KEEP) {
      const gone = index.shift()!;
      await this.ctx.storage.delete(`art:${gone}`);
      // To be asked for again, should its song come back.
      this.requested.delete(gone);
    }
    await this.ctx.storage.put("artIndex", index);
    this.releaseArtworkWaiters(artworkID);
    return json(201, { artworkID, contentType, byteCount: data.byteLength });
  }

  /** True while the Mac has been asked for this artwork and could still upload it. */
  private artworkUploadPending(artworkID: string): boolean {
    const asked = this.requested.get(artworkID);
    return asked !== undefined && Date.now() - asked < ARTWORK_PENDING_MS && this.macSocket() !== undefined;
  }

  /** Resolves when the upload lands, the Mac says it can't, or `ms` passes. */
  private waitForArtwork(artworkID: string, ms: number): Promise<void> {
    return new Promise((resolve) => {
      const waiters = this.artworkWaiters.get(artworkID) ?? new Set<() => void>();
      this.artworkWaiters.set(artworkID, waiters);
      const finish = () => {
        clearTimeout(timer);
        waiters.delete(finish);
        if (waiters.size === 0 && this.artworkWaiters.get(artworkID) === waiters) this.artworkWaiters.delete(artworkID);
        resolve();
      };
      const timer = setTimeout(finish, ms);
      waiters.add(finish);
    });
  }

  private releaseArtworkWaiters(artworkID: string): void {
    const waiters = this.artworkWaiters.get(artworkID);
    if (!waiters) return;
    this.artworkWaiters.delete(artworkID);
    for (const finish of [...waiters]) finish();
  }

  private async getArtwork(request: Request, url: URL, record: PairingRecord, artworkID: string): Promise<Response> {
    let allowed = await verifySignature(record.artworkKey, artworkID, url.searchParams.get("sig"));
    if (!allowed) {
      const token = bearer(request);
      allowed = !!token && parseToken(token)?.kind === "phone" && sameHash(await sha256Hex(token), record.phoneTokenHash);
    }
    if (!allowed) throw new HttpError(401, "unauthorized");
    let art = await this.ctx.storage.get<StoredArtwork>(`art:${artworkID}`);
    if (!art && this.artworkUploadPending(artworkID)) {
      await this.waitForArtwork(artworkID, ARTWORK_UPLOAD_WAIT_MS);
      art = await this.ctx.storage.get<StoredArtwork>(`art:${artworkID}`);
    }
    if (!art) throw new HttpError(404, "not_found");
    void this.followUpAfterDownload(artworkID);
    return new Response(art.data, {
      headers: {
        "Content-Type": art.contentType,
        "Cache-Control": "private, max-age=31536000, immutable",
        "X-Content-Type-Options": "nosniff",
        "X-Protocol-Version": String(PROTOCOL_VERSION),
      },
    });
  }

  /** The last pushed update again, once the phone has its artwork; see ARTWORK_DOWNLOAD_FOLLOW_UP_MS. */
  private async followUpAfterDownload(artworkID: string): Promise<void> {
    if (this.downloadFollowUp?.artworkID === artworkID) return;
    this.downloadFollowUp = { artworkID, startedAt: Date.now() };
    await new Promise((resolve) => setTimeout(resolve, Number(this.env.ARTWORK_DOWNLOAD_FOLLOW_UP_MS ?? ARTWORK_DOWNLOAD_FOLLOW_UP_MS)));
    await this.refreshActivityArtwork(artworkID, "after the download");
    const session = await this.ctx.storage.get<Session>("session");
    const playback = await this.ctx.storage.get<PlaybackMessage>("playback");
    const tokens = await this.tokens();
    const token = session && tokens.session?.sessionID === session.sessionID ? tokens.session.token : undefined;
    if (!session || !token || !playback || session.pushedArtworkID !== artworkID || playback.revision !== session.pushedRevision) {
      // Not (or no longer) the artwork on the phone: a later download may still count.
      if (this.downloadFollowUp?.artworkID === artworkID) this.downloadFollowUp = undefined;
      return;
    }
    await this.push("update", token, await this.attributes(session, playback));
  }

  // MARK: Continue from iPhone (API-v1 §14)

  /**
   * The Mac asks for the phone's music. The phone's app is woken by a
   * background push; if it hasn't said anything within HAND_BACK_NOTIFY_MS,
   * the alarm shows a notification instead. A new request replaces the last.
   */
  private async handBackRequested(requestID: unknown, library?: unknown, remember?: unknown): Promise<void> {
    if (!isUUID(requestID)) {
      this.sendToMac({ type: "error", error: { code: "invalid_frame", message: "hand-back-request needs a UUID requestID" } });
      return;
    }
    const now = Date.now();
    const handBack: HandBack = {
      requestID,
      askedAt: now,
      notifyAt: now + this.handBackNotifyAfter,
      expiresAt: now + this.handBackLifetime,
      answered: false,
      notified: false,
    };
    // Anything else is dropped, so the phone treats the request as having no choice.
    if (isLibraryChoice(library)) handBack.library = library;
    if (typeof remember === "boolean" && handBack.library) handBack.remember = remember;
    const token = (await this.tokens()).device;
    if (!token) {
      console.log(`hand-back ${short(requestID)}: no device token`);
      this.sendToMac({ type: "hand-back-status", requestID, status: "unreachable" });
      return;
    }
    await this.ctx.storage.put("handBack", handBack);
    const result = await this.pushSender().sendBackground(makeHandBackWake(token, handBackRequestFor(handBack)));
    console.log(`hand-back ${short(requestID)}: background push → ${result.status}${result.reason ? ` ${result.reason}` : ""}`);
    if (await this.dropDeadDeviceToken(token, result)) {
      await this.ctx.storage.delete("handBack");
      this.sendToMac({ type: "hand-back-status", requestID, status: "unreachable" });
      return;
    }
    if (result.status >= 200 && result.status < 300) {
      this.sendToMac({ type: "hand-back-status", requestID, status: "asked" });
    } else {
      // APNs took no background push: show the notification now.
      handBack.notifyAt = now;
      await this.ctx.storage.put("handBack", handBack);
    }
    await this.scheduleAlarm();
    if (handBack.notifyAt <= now) await this.notifyHandBack();
  }

  /** The phone's progress. Any status means it's awake: no notification needed. */
  private async handBackStatus(request: Request): Promise<Response> {
    const body = await readJSON<{ requestID?: string; status?: string; item?: unknown }>(request);
    if (!isUUID(body?.requestID) || !isHandBackStatus(body?.status)) {
      throw new HttpError(400, "invalid_request", "requestID must be a UUID and status a short word");
    }
    const handBack = await this.ctx.storage.get<HandBack>("handBack");
    if (!handBack || handBack.requestID.toLowerCase() !== body.requestID.toLowerCase()) return empty();
    if (!handBack.answered) {
      handBack.answered = true;
      await this.ctx.storage.put("handBack", handBack);
      await this.scheduleAlarm();
    }
    console.log(`hand-back ${short(handBack.requestID)}: phone says ${body.status}`);
    // The playlist or album the phone asks about, for the Mac's dialog; a malformed one is dropped.
    const item = isHandBackLibraryItem(body.item) ? { kind: body.item.kind, name: body.item.name } : undefined;
    this.sendToMac({ type: "hand-back-status", requestID: handBack.requestID, status: body.status, ...(item ? { item } : {}) });
    return empty();
  }

  /** The background push got no answer in time: a notification whose tap hands back. */
  private async notifyHandBack(): Promise<void> {
    const handBack = await this.ctx.storage.get<HandBack>("handBack");
    if (!handBack || handBack.answered || handBack.notified) return;
    const token = (await this.tokens()).device;
    const record = await this.record();
    handBack.notified = true;
    await this.ctx.storage.put("handBack", handBack);
    if (!token || !record) {
      this.sendToMac({ type: "hand-back-status", requestID: handBack.requestID, status: "unreachable" });
      return;
    }
    const result = await this.pushSender().sendAlert(makeHandBackAlert(token, record.mac.name, handBackRequestFor(handBack)));
    console.log(`hand-back ${short(handBack.requestID)}: notification → ${result.status}${result.reason ? ` ${result.reason}` : ""}`);
    const delivered = result.status >= 200 && result.status < 300;
    if (!delivered) await this.dropDeadDeviceToken(token, result);
    this.sendToMac({ type: "hand-back-status", requestID: handBack.requestID, status: delivered ? "notified" : "unreachable" });
  }

  /** True, having forgotten it, when APNs says the device token is dead. */
  private async dropDeadDeviceToken(token: string, result: PushResult): Promise<boolean> {
    if (!tokenIsDead(result)) return false;
    const tokens = await this.tokens();
    if (tokens.device === token) {
      delete tokens.device;
      await this.ctx.storage.put("tokens", tokens);
    }
    return true;
  }

  // MARK: Timers

  /**
   * Pushes the paused state again, unchanged, during a pause (experiment, 23
   * November 2026). iOS gives the Lock Screen and StandBy to Apple Music about
   * 8 minutes into a pause, and only the app on screen wins them back; this
   * tests whether a session that keeps hearing from the relay is kept. Runs
   * only while a session exists, so a player swiped away or stopped from the
   * app (both end the session) gets nothing more.
   */
  private async keepAlive(session: Session): Promise<void> {
    session.keptAliveAt = Date.now();
    await this.ctx.storage.put("session", session);
    const playback = await this.ctx.storage.get<PlaybackMessage>("playback");
    if (!playback || stateOf(playback) === "playing") return;
    const tokens = await this.tokens();
    const token = tokens.session?.sessionID === session.sessionID ? tokens.session.token : undefined;
    if (!token) return;
    console.log(`session ${short(session.sessionID)}: keep-alive, paused ${Math.round((Date.now() - session.pausedSince!) / 60_000)} min`);
    await this.push("update", token, await this.attributes(session, playback));
  }

  async alarm(): Promise<void> {
    await this.onAlarm();
    await this.tellPhones();
  }

  private async onAlarm(): Promise<void> {
    const now = Date.now();
    const abandonedAt = await this.abandonedAt();
    if (abandonedAt !== undefined && now >= abandonedAt) {
      const record = await this.record();
      if (record) {
        await this.unpair(record, "relay");
        return;
      }
    }
    const session = await this.ctx.storage.get<Session>("session");
    const disconnectedAt = await this.ctx.storage.get<number>("macDisconnectedAt");
    if (session && !session.macAway && disconnectedAt && now - disconnectedAt >= this.disconnectGrace) {
      await this.markMacAway("disconnected");
    } else if (this.pausedTimeout > 0 && session?.pausedSince && now - session.pausedSince >= this.pausedTimeout) {
      await this.endSession("paused_too_long");
    }
    const current = await this.ctx.storage.get<Session>("session");
    const due = current ? this.keepAliveDue(current) : undefined;
    if (current && due !== undefined && now >= due) await this.keepAlive(current);
    const claims = await this.claims();
    let changed = false;
    for (const [id, claim] of Object.entries(claims)) {
      if (claim.expiresAt <= now) {
        delete claims[id];
        changed = true;
      }
    }
    if (changed) await this.ctx.storage.put("claims", claims);
    const handBack = await this.ctx.storage.get<HandBack>("handBack");
    if (handBack && now >= handBack.expiresAt) {
      await this.ctx.storage.delete("handBack");
    } else if (handBack && !handBack.answered && !handBack.notified && now >= handBack.notifyAt) {
      await this.notifyHandBack();
    }
    await this.scheduleAlarm();
  }

  /**
   * When the pairing counts as abandoned: its Mac last seen `abandonAfter`
   * ago, or created that long ago and never seen. Never while the Mac is
   * connected. `closing` is a socket on its way out.
   */
  private async abandonedAt(closing?: WebSocket): Promise<number | undefined> {
    if (this.abandonAfter <= 0) return undefined;
    if (this.ctx.getWebSockets("mac").some((s) => s !== closing && s.readyState === WebSocket.OPEN)) return undefined;
    const record = await this.record();
    if (!record) return undefined;
    const seen = (await this.ctx.storage.get<number>("macLastSeenAt")) ?? record.createdAt;
    return seen + this.abandonAfter;
  }

  private async scheduleAlarm(closing?: WebSocket): Promise<void> {
    const deadlines: number[] = [];
    const abandonedAt = await this.abandonedAt(closing);
    if (abandonedAt !== undefined) deadlines.push(abandonedAt);
    const session = await this.ctx.storage.get<Session>("session");
    const disconnectedAt = await this.ctx.storage.get<number>("macDisconnectedAt");
    if (session && !session.macAway && disconnectedAt) deadlines.push(disconnectedAt + this.disconnectGrace);
    if (this.pausedTimeout > 0 && session?.pausedSince) deadlines.push(session.pausedSince + this.pausedTimeout);
    const keepAliveDue = session ? this.keepAliveDue(session) : undefined;
    if (keepAliveDue !== undefined) deadlines.push(keepAliveDue);
    for (const claim of Object.values(await this.claims())) deadlines.push(claim.expiresAt);
    const handBack = await this.ctx.storage.get<HandBack>("handBack");
    if (handBack) deadlines.push(handBack.answered || handBack.notified ? handBack.expiresAt : handBack.notifyAt);
    if (deadlines.length === 0) {
      await this.ctx.storage.deleteAlarm();
      return;
    }
    // Setting one is charged as a row written, reading it a thousandth of that; most changes leave it where it was.
    const due = Math.min(...deadlines);
    if ((await this.ctx.storage.getAlarm()) !== due) await this.ctx.storage.setAlarm(due);
  }

  // MARK: Helpers

  private async record(): Promise<PairingRecord | undefined> {
    return this.ctx.storage.get<PairingRecord>("record");
  }

  private async claims(): Promise<Record<string, Claim>> {
    return (await this.ctx.storage.get<Record<string, Claim>>("claims")) ?? {};
  }

  private async tokens(): Promise<PushTokens> {
    return (await this.ctx.storage.get<PushTokens>("tokens")) ?? {};
  }

  private macSocket(): WebSocket | undefined {
    return this.ctx.getWebSockets("mac").find((ws) => ws.readyState === WebSocket.OPEN);
  }

  private sendToMac(frame: RelayFrame): void {
    const ws = this.macSocket();
    if (ws) this.send(ws, frame);
  }

  private send(ws: WebSocket, frame: RelayFrame): void {
    try {
      ws.send(JSON.stringify(frame));
    } catch {
      // closing; the Mac resynchronises on reconnect
    }
  }
}

function iso(ms: number): string {
  return new Date(ms).toISOString();
}

/** First 8 characters, for logs. Never applied to secrets. */
function short(id: string): string {
  return id.slice(0, 8);
}
