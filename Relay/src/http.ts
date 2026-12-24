import { PROTOCOL_VERSION } from "./protocol";

export class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message?: string,
    readonly retryAfter?: number,
  ) {
    super(message ?? code);
  }
}

export function json(status: number, body: unknown, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "X-Protocol-Version": String(PROTOCOL_VERSION), ...headers },
  });
}

export function empty(status = 204): Response {
  return new Response(null, { status, headers: { "X-Protocol-Version": String(PROTOCOL_VERSION) } });
}

export function errorResponse(e: HttpError): Response {
  const error: Record<string, unknown> = { code: e.code };
  if (e.message && e.message !== e.code) error.message = e.message;
  if (e.retryAfter !== undefined) error.retryAfter = e.retryAfter;
  const headers: Record<string, string> = e.retryAfter !== undefined ? { "Retry-After": String(Math.ceil(e.retryAfter)) } : {};
  return json(e.status, { error }, headers);
}

/** Parses a JSON body of at most `limit` bytes. */
export async function readJSON<T>(request: Request, limit = 64 * 1024): Promise<T> {
  const length = Number(request.headers.get("Content-Length") ?? "0");
  if (length > limit) throw new HttpError(413, "payload_too_large");
  const textBody = await request.text();
  if (textBody.length > limit) throw new HttpError(413, "payload_too_large");
  try {
    return JSON.parse(textBody) as T;
  } catch {
    throw new HttpError(400, "invalid_request", "body is not JSON");
  }
}

/**
 * Who to count a request against. An IPv6 home or phone has a whole /64 to
 * choose addresses from, so it counts as one.
 */
export function clientIP(request: Request): string {
  const address = request.headers.get("CF-Connecting-IP") ?? "local";
  if (!address.includes(":")) return address;
  const v4 = /^::ffff:(\d+\.\d+\.\d+\.\d+)$/i.exec(address);
  if (v4) return v4[1];
  const [head, tail] = address.toLowerCase().split("::");
  const front = head ? head.split(":") : [];
  const back = tail ? tail.split(":") : [];
  const groups = tail === undefined ? front : [...front, ...Array(Math.max(0, 8 - front.length - back.length)).fill("0"), ...back];
  return groups.slice(0, 4).map((g) => g.replace(/^0+(?=.)/, "")).join(":") + "::/64";
}
