const TICKET_TTL_MS = 60_000;
const TICKET_KEY_PREFIX = "voice-ticket:";

function validSessionId(value) {
  return typeof value === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

function validUid(value) {
  return typeof value === "string" &&
    value.length >= 1 &&
    value.length <= 128;
}

function validTicket(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{43}$/.test(value);
}

function encodeBase64Url(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);

  return btoa(binary)
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/g, "");
}

async function sha256(value) {
  const bytes = new TextEncoder().encode(value);
  const digest = await crypto.subtle.digest("SHA-256", bytes);

  return encodeBase64Url(new Uint8Array(digest));
}

function constantTimeEqual(left, right) {
  if (typeof left !== "string" || typeof right !== "string") {
    return false;
  }

  const a = new TextEncoder().encode(left);
  const b = new TextEncoder().encode(right);

  let difference = a.length ^ b.length;
  const length = Math.max(a.length, b.length);

  for (let i = 0; i < length; i += 1) {
    difference |= (a[i] ?? 0) ^ (b[i] ?? 0);
  }

  return difference === 0;
}

export function generateVoiceTicket() {
  const bytes = crypto.getRandomValues(new Uint8Array(32));

  return encodeBase64Url(bytes);
}

export async function createVoiceTicketRecord({
  sessionId,
  firebaseUid,
  ticket,
  now = Date.now(),
}) {
  if (!validSessionId(sessionId)) {
    throw new TypeError("Invalid voice session ID.");
  }

  if (!validUid(firebaseUid)) {
    throw new TypeError("Invalid Firebase user ID.");
  }

  if (!validTicket(ticket)) {
    throw new TypeError("Invalid voice ticket.");
  }

  if (!Number.isFinite(now)) {
    throw new TypeError("Invalid ticket creation time.");
  }

  return {
    sessionId,
    firebaseUid,
    ticketHash: await sha256(ticket),
    createdAt: now,
    expiresAt: now + TICKET_TTL_MS,
    consumed: false,
  };
}

export async function consumeVoiceTicket({
  storage,
  sessionId,
  ticket,
  now = Date.now(),
}) {
  if (!storage || typeof storage.transaction !== "function") {
    throw new TypeError("Durable Object transactional storage is required.");
  }

  if (!validSessionId(sessionId) || !validTicket(ticket)) {
    return { ok: false, reason: "invalid_ticket" };
  }

  if (!Number.isFinite(now)) {
    return { ok: false, reason: "invalid_time" };
  }

  const key = `${TICKET_KEY_PREFIX}${sessionId}`;
  const suppliedHash = await sha256(ticket);

  return storage.transaction(async transaction => {
    const record = await transaction.get(key);

    if (!record || record.sessionId !== sessionId) {
      return { ok: false, reason: "invalid_ticket" };
    }

    if (record.consumed) {
      return { ok: false, reason: "already_used" };
    }

    if (now >= record.expiresAt) {
      await transaction.delete(key);
      return { ok: false, reason: "expired" };
    }

    if (!constantTimeEqual(record.ticketHash, suppliedHash)) {
      return { ok: false, reason: "invalid_ticket" };
    }

    await transaction.delete(key);

    return {
      ok: true,
      firebaseUid: record.firebaseUid,
      sessionId: record.sessionId,
    };
  });
}

export async function storeVoiceTicket(storage, record) {
  if (!storage || typeof storage.put !== "function") {
    throw new TypeError("Durable Object storage is required.");
  }

  if (
    !record ||
    !validSessionId(record.sessionId) ||
    !validUid(record.firebaseUid) ||
    typeof record.ticketHash !== "string" ||
    !Number.isFinite(record.expiresAt)
  ) {
    throw new TypeError("Invalid voice ticket record.");
  }

  const key = `${TICKET_KEY_PREFIX}${record.sessionId}`;

  await storage.put(key, record);

  return {
    sessionId: record.sessionId,
    expiresAt: record.expiresAt,
  };
}

export const VOICE_TICKET_TTL_MS = TICKET_TTL_MS;
