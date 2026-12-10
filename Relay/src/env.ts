import type { Directory } from "./directory";
import type { Pairing } from "./pairing";

export interface Env {
  PAIRING: DurableObjectNamespace<Pairing>;
  DIRECTORY: DurableObjectNamespace<Directory>;
  /** "mock" (default) or "apns". */
  PUSH_MODE?: string;
  APNS_ENVIRONMENT?: string;
  APNS_TOPIC?: string;
  /** Secrets, only for PUSH_MODE=apns. Never logged. */
  APNS_KEY_P8?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  /** "1" enables /v1/dev/*. Off for any public deployment. */
  DEV_ENDPOINTS?: string;
  /** Base for artwork URLs; defaults to the origin the Mac connected to. */
  PUBLIC_BASE_URL?: string;
  ACK_TIMEOUT_MS?: string;
  DISCONNECT_GRACE_MS?: string;
  PAUSED_TIMEOUT_MS?: string;
  /**
   * Experiment (23 November 2026): while the Mac is paused, the paused state is
   * pushed to the phone again this often, to see whether it stops iOS handing
   * the Lock Screen and StandBy to Apple Music about 8 minutes into a pause.
   * 0, the default, turns it off.
   */
  PAUSED_KEEP_ALIVE_MS?: string;
  /** How far into a pause the keep-alive runs. Default 1 hour. */
  PAUSED_KEEP_ALIVE_FOR_MS?: string;
  /** A Mac that plays after this long not playing sends the phone a reminder, if it asked for them. Default 8 minutes, about when iOS gives StandBy to the phone's own Apple Music. */
  REMIND_AFTER_MS?: string;
  /** Delay of the repeat update that keeps the phone's extension awake for new artwork. Default 700. */
  ARTWORK_FOLLOW_UP_MS?: string;
  ARTWORK_DOWNLOAD_FOLLOW_UP_MS?: string;
  /** Delay before an update to the card that brings only the cover goes again, unless the phone downloaded the cover meanwhile. Default 1500. */
  ARTWORK_REPEAT_MS?: string;
  /** How long a card waits for the Mac to say which song is playing. Default 5000. */
  ACTIVITY_SONG_WAIT_MS?: string;
  /** When a card's first updates on its channel go again. Default 2500. */
  ACTIVITY_SETTLE_MS?: string;
  /** Topic for reminder alerts; defaults to APNS_TOPIC without ".push-type.nowplaying". */
  APNS_APP_TOPIC?: string;
  /** Continue from iPhone: how long the background push gets before the notification. Default 5000. */
  HAND_BACK_NOTIFY_MS?: string;
  /** Continue from iPhone: when a request is forgotten. Default 120000. */
  HAND_BACK_EXPIRY_MS?: string;
  /** A pairing whose Mac hasn't connected for this long is deleted, as if unpaired. Default 90 days; 0 keeps pairings for good. */
  ABANDON_AFTER_MS?: string;
}

export function directory(env: Env) {
  return env.DIRECTORY.get(env.DIRECTORY.idFromName("directory"));
}

export function pairing(env: Env, pairingID: string) {
  return env.PAIRING.get(env.PAIRING.idFromName(pairingID));
}
