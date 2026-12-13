import test from "node:test";
import assert from "node:assert/strict";

import {
  generateVoiceTicket,
  createVoiceTicketRecord,
  consumeVoiceTicket,
  storeVoiceTicket,
  VOICE_TICKET_TTL_MS,
} from "../ticket-store.mjs";

const SESSION_ID = "123e4567-e89b-42d3-a456-426614174000";
const UID = "firebase-user-123";

function makeStorage() {
  const records = new Map();

  return {
    records,

    async put(key, value) {
      records.set(key, structuredClone(value));
    },

    async get(key) {
      const value = records.get(key);
      return value === undefined ? undefined : structuredClone(value);
    },

    async delete(key) {
      return records.delete(key);
    },

    async transaction(callback) {
      // Serialize transactions to model atomic ticket consumption.
      const result = await callback({
        get: async key => {
          const value = records.get(key);
          return value === undefined ? undefined : structuredClone(value);
        },
        delete: async key => records.delete(key),
      });

      return result;
    },
  };
}

async function issue(storage, options = {}) {
  const ticket = generateVoiceTicket();

  const record = await createVoiceTicketRecord({
    sessionId: SESSION_ID,
    firebaseUid: UID,
    ticket,
    now: options.now ?? 1_000_000,
  });

  await storeVoiceTicket(storage, record);

  return { ticket, record };
}

test("generated voice tickets contain 256 bits of random material", () => {
  const first = generateVoiceTicket();
  const second = generateVoiceTicket();

  assert.match(first, /^[A-Za-z0-9_-]{43}$/);
  assert.notEqual(first, second);
});

test("ticket records store a hash rather than the raw ticket", async () => {
  const ticket = generateVoiceTicket();

  const record = await createVoiceTicketRecord({
    sessionId: SESSION_ID,
    firebaseUid: UID,
    ticket,
    now: 1000,
  });

  assert.equal(record.sessionId, SESSION_ID);
  assert.equal(record.firebaseUid, UID);
  assert.equal(record.expiresAt, 1000 + VOICE_TICKET_TTL_MS);
  assert.equal(record.consumed, false);
  assert.notEqual(record.ticketHash, ticket);
  assert.equal(Object.hasOwn(record, "ticket"), false);
});

test("valid ticket is consumed and returns its Firebase identity", async () => {
  const storage = makeStorage();
  const { ticket } = await issue(storage);

  const result = await consumeVoiceTicket({
    storage,
    sessionId: SESSION_ID,
    ticket,
    now: 1_001_000,
  });

  assert.deepEqual(result, {
    ok: true,
    firebaseUid: UID,
    sessionId: SESSION_ID,
  });
});

test("a consumed ticket cannot be reused", async () => {
  const storage = makeStorage();
  const { ticket } = await issue(storage);

  const first = await consumeVoiceTicket({
    storage,
    sessionId: SESSION_ID,
    ticket,
    now: 1_001_000,
  });

  const second = await consumeVoiceTicket({
    storage,
    sessionId: SESSION_ID,
    ticket,
    now: 1_001_001,
  });

  assert.equal(first.ok, true);
  assert.equal(second.ok, false);
  assert.equal(second.reason, "invalid_ticket");
});

test("incorrect ticket is rejected without consuming the valid ticket", async () => {
  const storage = makeStorage();
  const { ticket } = await issue(storage);

  const wrong = await consumeVoiceTicket({
    storage,
    sessionId: SESSION_ID,
    ticket: generateVoiceTicket(),
    now: 1_001_000,
  });

  assert.equal(wrong.ok, false);

  const correct = await consumeVoiceTicket({
    storage,
    sessionId: SESSION_ID,
    ticket,
    now: 1_001_001,
  });

  assert.equal(correct.ok, true);
});

test("expired tickets are rejected and deleted", async () => {
  const storage = makeStorage();
  const { ticket, record } = await issue(storage);

  const result = await consumeVoiceTicket({
    storage,
    sessionId: SESSION_ID,
    ticket,
    now: record.expiresAt,
  });

  assert.equal(result.ok, false);
  assert.equal(result.reason, "expired");
  assert.equal(
    storage.records.has(`voice-ticket:${SESSION_ID}`),
    false,
  );
});

test("tickets cannot be transferred to another session ID", async () => {
  const storage = makeStorage();
  const { ticket } = await issue(storage);

  const result = await consumeVoiceTicket({
    storage,
    sessionId: "123e4567-e89b-42d3-b456-426614174000",
    ticket,
    now: 1_001_000,
  });

  assert.equal(result.ok, false);
});

test("invalid session IDs and user IDs are rejected", async () => {
  const ticket = generateVoiceTicket();

  await assert.rejects(
    createVoiceTicketRecord({
      sessionId: "not-a-uuid",
      firebaseUid: UID,
      ticket,
    }),
    /session ID/,
  );

  await assert.rejects(
    createVoiceTicketRecord({
      sessionId: SESSION_ID,
      firebaseUid: "",
      ticket,
    }),
    /Firebase user ID/,
  );
});

test("invalid ticket formats are rejected", async () => {
  const storage = makeStorage();

  const result = await consumeVoiceTicket({
    storage,
    sessionId: SESSION_ID,
    ticket: "short",
  });

  assert.equal(result.ok, false);
  assert.equal(result.reason, "invalid_ticket");
});
