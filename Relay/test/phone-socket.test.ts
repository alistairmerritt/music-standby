import { evictDurableObject, runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { MacSocket, PhoneSocket, call, createMac, newCommandID, pairPhone, pairingStub, playback, session } from "./helpers";

async function open() {
  const { pairingID, macToken } = await createMac();
  const mac = await MacSocket.connect(macToken);
  const phoneToken = await pairPhone(mac, macToken);
  const phone = await PhoneSocket.connect(phoneToken);
  await phone.until((p) => p.states.length === 1, "the first state");
  return { pairingID, macToken, mac, phoneToken, phone };
}
const settle = (ms = 150) => new Promise((r) => setTimeout(r, ms));
const last = (p: PhoneSocket) => p.states[p.states.length - 1];

describe("the open app's socket", () => {
  it("says at once what GET /v1/session says", async () => {
    const { phone, phoneToken } = await open();
    expect(phone.states[0]).toEqual(await session(phoneToken));
  });

  it("sends each change once, ending on what a read would find", async () => {
    const { mac, phone, phoneToken } = await open();
    for (const title of ["Low Sun", "Small Hours", "Ticket Hall"]) {
      const message = playback();
      mac.send({ type: "state", message: { ...message, track: { ...message.track!, title } } });
      await phone.until((p) => last(p).playback?.track.title === title, title);
    }
    await settle();
    expect(last(phone)).toEqual(await session(phoneToken));
    const sent = phone.states.map((s) => JSON.stringify(s));
    expect(sent.filter((s, i) => s === sent[i - 1])).toEqual([]);
    const revisions = phone.states.flatMap((s) => (s.playback ? [s.playback.revision] : []));
    expect(revisions).toEqual([...revisions].sort((a, b) => a - b));
  });

  it("is silent while nothing changes, and when the same state comes again", async () => {
    const { mac, phone, phoneToken } = await open();
    const message = playback();
    mac.send({ type: "state", message });
    await phone.until((p) => last(p).playback?.revision === message.revision, "the song");
    await settle();
    const before = phone.states.length;
    mac.send({ type: "state", message });
    for (let i = 0; i < 5; i++) await session(phoneToken);
    await settle();
    expect(phone.states.length).toBe(before);
  });

  it("tells it the Mac went to sleep, was lost, and came back", async () => {
    const { mac, macToken, phone } = await open();
    mac.send({ type: "goodbye", reason: "sleep" });
    mac.close();
    await phone.until((p) => last(p).macConnected === false && last(p).macAway === "asleep", "asleep");
    const again = await MacSocket.connect(macToken);
    await phone.until((p) => last(p).macConnected === true, "back");
    again.close(1001);
    await phone.until((p) => last(p).macConnected === false && last(p).macAway === "lost", "lost");
  });

  it("doesn't take the Mac for gone when the app closes, or the app for a Mac", async () => {
    const { mac, phone, phoneToken } = await open();
    phone.ws.send(JSON.stringify({ type: "goodbye", reason: "quit" }));
    phone.ws.send(JSON.stringify({ type: "state", message: playback() }));
    phone.ws.close(1000, "done");
    await settle();
    const state = await session(phoneToken);
    expect(state.macConnected).toBe(true);
    expect(state.playback).toBeUndefined();
    expect(mac.closed).toBeUndefined();
  });

  it("never sends a command to the app instead of the Mac", async () => {
    const { mac, phone, phoneToken } = await open();
    const id = newCommandID();
    const answer = call("POST", "/v1/commands", { token: phoneToken, body: { command: { id, kind: "next", issuedAt: new Date().toISOString() } }, headers: { "Idempotency-Key": id } });
    const frame = await mac.next("command");
    mac.send({ type: "ack", ack: { commandID: frame.command.id, accepted: true, revision: 1 } });
    expect((await answer).status).toBe(200);
    expect(phone.states.every((s) => s.mac && !s.type)).toBe(true);
  });

  it("refuses a Mac's credential, a wrong one, and a plain GET", async () => {
    const { macToken, phoneToken, pairingID } = await open();
    expect((await PhoneSocket.request(macToken)).status).toBe(404);
    expect((await PhoneSocket.request(`msb1.phone.${pairingID}.${"A".repeat(43)}`)).status).toBe(401);
    expect((await call("GET", "/v1/session/socket", { token: phoneToken })).status).toBe(400);
  });

  it("closes when unpaired, and when another phone takes its place", async () => {
    const first = await open();
    await call("DELETE", "/v1/pairing", { token: first.phoneToken });
    await first.phone.until((p) => p.closed?.code === 4410, "closed on unpairing");

    const { mac, macToken, phone, phoneToken } = await open();
    await pairPhone(mac, macToken);
    await phone.until((p) => p.closed?.code === 4410, "closed on being replaced");
    expect((await PhoneSocket.request(phoneToken)).status).toBe(401);
    const seen = phone.states.length;
    mac.send({ type: "state", message: playback() });
    await settle();
    expect(phone.states.length).toBe(seen);
  });

  it("keeps four, closing the oldest", async () => {
    const { phone, phoneToken } = await open();
    const more: PhoneSocket[] = [];
    for (let i = 0; i < 4; i++) { more.push(await PhoneSocket.connect(phoneToken)); await settle(5); }
    await phone.until((p) => p.closed?.code === 4409, "the oldest closed");
    await settle();
    expect(more.every((p) => !p.closed)).toBe(true);
  });

  it("carries on after the object has hibernated, without repeating itself", async () => {
    const { pairingID, mac, phone } = await open();
    const first = playback();
    mac.send({ type: "state", message: first });
    await phone.until((p) => last(p).playback?.revision === first.revision, "the first song");
    await settle(900); // past the follow-up for artwork
    const before = phone.states.length;
    await evictDurableObject(pairingStub(pairingID));
    await runInDurableObject(pairingStub(pairingID), () => undefined);
    await settle();
    expect(phone.states.length).toBe(before);
    const second = playback();
    mac.send({ type: "state", message: second });
    await phone.until((p) => last(p).playback?.revision === second.revision, "the next song");
  });
});
