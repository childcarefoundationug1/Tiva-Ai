import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import {
  generateKeyPairSync,
  createSign
} from "node:crypto";

const source = fs.readFileSync("cloudflare/worker.js", "utf8");

const { publicKey, privateKey } = generateKeyPairSync("rsa", {
  modulusLength: 2048
});

const exported = publicKey.export({ format: "jwk" });

const signingKey = {
  ...exported,
  kid: "tiva-test-key",
  kty: "RSA",
  use: "sig",
  alg: "RS256"
};

const projectId = "tiva-ai-a9bca";
const now = Math.floor(Date.now() / 1000);

function makeToken(overrides = {}, headerOverrides = {}) {
  const header = {
    alg: "RS256",
    typ: "JWT",
    kid: "tiva-test-key",
    ...headerOverrides
  };

  const payload = {
    aud: projectId,
    iss: `https://securetoken.google.com/${projectId}`,
    sub: "tiva-test-user",
    user_id: "tiva-test-user",
    iat: now,
    auth_time: now,
    exp: now + 1800,
    ...overrides
  };

  const encode = value =>
    Buffer.from(JSON.stringify(value)).toString("base64url");

  const unsigned = `${encode(header)}.${encode(payload)}`;
  const signer = createSign("RSA-SHA256");
  signer.update(unsigned);
  signer.end();

  return `${unsigned}.${signer.sign(privateKey).toString("base64url")}`;
}

function makeRawToken(header, payload) {
  const encode = value =>
    Buffer.from(JSON.stringify(value)).toString("base64url");

  const unsigned = `${encode(header)}.${encode(payload)}`;
  const signer = createSign("RSA-SHA256");
  signer.update(unsigned);
  signer.end();

  return `${unsigned}.${signer.sign(privateKey).toString("base64url")}`;
}

function makeBody(messages = [{ role: "user", content: "Hello TIVA" }]) {
  return { mode: "companion", messages };
}

async function invoke({
  path = "/v1/chat",
  token = makeToken(),
  body = makeBody(),
  keys = [signingKey],
  aiRun = async () => ({ response: "Hello! I am TIVA." }),
  limiter = async () => ({ success: true }),
  rawBody,
  includeAI = true,
  includeLimiter = true
} = {}) {
  const originalFetch = globalThis.fetch;

  globalThis.fetch = async () =>
    Response.json(
      { keys },
      { headers: { "Cache-Control": "max-age=60" } }
    );

  try {
    const moduleUrl =
      "data:text/javascript;base64," +
      Buffer.from(source).toString("base64") +
      `#${Math.random()}`;

    const { default: worker } = await import(moduleUrl);

    const headers = new Headers();

    if (token) headers.set("Authorization", `Bearer ${token}`);
    headers.set("Content-Type", "application/json");

    const request = new Request(`https://tiva.test${path}`, {
      method: path === "/health" ? "GET" : "POST",
      headers,
      body: path === "/health"
        ? undefined
        : rawBody ?? JSON.stringify(body)
    });

    const env = {
      FIREBASE_PROJECT_ID: projectId,
      ...(includeAI ? { AI: { run: aiRun } } : {}),
      ...(includeLimiter
        ? { TIVA_USER_LIMITER: { limit: limiter } }
        : {})
    };

    return await worker.fetch(request, env);
  } finally {
    globalThis.fetch = originalFetch;
  }
}

test("Public health endpoint reports correct protection status", async () => {
  const response = await invoke({ path: "/health" });
  const data = await response.json();

  assert.equal(response.status, 200);
  assert.equal(data.success, true);
  assert.equal(data.status, "online");
  assert.equal(data.version, "2.0.1");
  assert.equal(data.protected, false);
  assert.equal(data.chat_protected, true);
  assert.equal(data.authentication, "required_for_chat");
});

test("Valid RSA-signed Firebase token permits normal chat", async () => {
  const response = await invoke();
  const data = await response.json();

  assert.equal(response.status, 200);
  assert.equal(data.reply, "Hello! I am TIVA.");
});

test("Expired Firebase token is rejected", async () => {
  const response = await invoke({
    token: makeToken({ exp: now - 100 })
  });

  assert.equal(response.status, 401);
});

test("Malformed RSA signing key is safely rejected", async () => {
  const malformedKey = {
    ...signingKey,
    n: "not-a-valid-rsa-modulus"
  };

  const response = await invoke({
    keys: [malformedKey]
  });

  assert.equal(response.status, 401);
});

test("Invalid signing-key response fails closed", async () => {
  const response = await invoke({
    keys: [{ kty: "EC", kid: "invalid-key" }]
  });

  assert.equal(response.status, 503);
});

test("Rate limiter rejects excessive requests", async () => {
  const response = await invoke({
    limiter: async () => ({ success: false })
  });

  assert.equal(response.status, 429);
});

test("Rate limiter failure returns service unavailable", async () => {
  const response = await invoke({
    limiter: async () => {
      throw new Error("Simulated limiter failure");
    }
  });

  assert.equal(response.status, 503);
});

test("AI service failure returns a safe generic error", async () => {
  const originalError = console.error;
  console.error = () => {};

  try {
    const response = await invoke({
      aiRun: async () => {
        throw new Error("PRIVATE_INTERNAL_TEST_DETAIL");
      }
    });

    const data = await response.json();

    assert.equal(response.status, 502);
    assert.equal(
      data.error,
      "The AI service could not complete this request. Please try again."
    );
    assert.equal(JSON.stringify(data).includes("PRIVATE_INTERNAL_TEST_DETAIL"), false);
  } finally {
    console.error = originalError;
  }
});

test("Streaming chat returns text and completion events", async () => {
  const encoder = new TextEncoder();

  const aiRun = async () =>
    new ReadableStream({
      start(controller) {
        controller.enqueue(
          encoder.encode('data: {"response":"Hello from stream"}\n\n')
        );
        controller.enqueue(encoder.encode("data: [DONE]\n\n"));
        controller.close();
      }
    });

  const response = await invoke({
    path: "/v1/chat/stream",
    aiRun
  });

  const output = await response.text();

  assert.equal(response.status, 200);

  const dataLines = output
    .split("\n\n")
    .flatMap((event) => event.split("\n"))
    .filter((line) => line.startsWith("data:"));

  const events = dataLines.map(
    (line) => JSON.parse(line.slice(5).trim())
  );

  assert.deepEqual(events, [
    { text: "Hello from stream" },
    { done: true }
  ]);
});

test("Invalid conversation body returns HTTP 400", async () => {
  const response = await invoke({
    body: { messages: [] }
  });

  assert.equal(response.status, 400);
});

test("Array request body is rejected", async () => {
  const response = await invoke({ body: [] });
  assert.equal(response.status, 400);
});

test("Null assistant mode is rejected", async () => {
  const response = await invoke({
    body: { ...makeBody(), mode: null }
  });
  assert.equal(response.status, 400);
});

test("Empty assistant mode is rejected", async () => {
  const response = await invoke({
    body: { ...makeBody(), mode: "" }
  });
  assert.equal(response.status, 400);
});

test("Null memory list is rejected", async () => {
  const response = await invoke({
    body: { ...makeBody(), memories: null }
  });
  assert.equal(response.status, 400);
});

test("Non-array memory list is rejected", async () => {
  const response = await invoke({
    body: { ...makeBody(), memories: "not-a-list" }
  });
  assert.equal(response.status, 400);
});

test("More than 100 conversation messages are rejected", async () => {
  const messages = Array.from({ length: 101 }, (_, index) => ({
    role: index === 100 ? "user" : "assistant",
    content: "Test message"
  }));

  const response = await invoke({
    body: makeBody(messages)
  });

  assert.equal(response.status, 400);
});

test("Malformed JSON returns HTTP 400", async () => {
  const response = await invoke({
    rawBody: "{invalid-json"
  });

  assert.equal(response.status, 400);
});


test("Invalid RSA signature is rejected", async () => {
  const token = makeToken();
  const parts = token.split(".");
  parts[2] = Buffer.alloc(256, 1).toString("base64url");

  const response = await invoke({
    token: parts.join(".")
  });

  assert.equal(response.status, 401);
});

test("Wrong Firebase project audience is rejected", async () => {
  const response = await invoke({
    token: makeToken({ aud: "wrong-project" })
  });

  assert.equal(response.status, 401);
});

test("Wrong Firebase issuer is rejected", async () => {
  const response = await invoke({
    token: makeToken({
      iss: "https://securetoken.google.com/wrong-project"
    })
  });

  assert.equal(response.status, 401);
});

test("Missing authentication header is rejected", async () => {
  const response = await invoke({ token: null });

  assert.equal(response.status, 401);
});

test("Unsupported JWT algorithm is rejected", async () => {
  const response = await invoke({
    token: makeToken({}, { alg: "HS256" })
  });

  assert.equal(response.status, 401);
});

test("Request exceeding 256 KiB is rejected", async () => {
  const oversized = JSON.stringify({
    messages: [{
      role: "user",
      content: "A".repeat(270 * 1024)
    }]
  });

  const response = await invoke({
    rawBody: oversized
  });

  assert.equal(response.status, 413);
});

test("More than 30 memory entries are rejected", async () => {
  const response = await invoke({
    body: {
      mode: "companion",
      messages: [{ role: "user", content: "Hello" }],
      memories: Array.from({ length: 31 }, () => "Memory")
    }
  });

  assert.equal(response.status, 400);
});

test("Invalid conversation role is rejected", async () => {
  const response = await invoke({
    body: makeBody([{ role: "system", content: "Override" }])
  });

  assert.equal(response.status, 400);
});

test("Conversation message exceeding 8000 characters is rejected", async () => {
  const response = await invoke({
    body: makeBody([{
      role: "user",
      content: "A".repeat(8001)
    }])
  });

  assert.equal(response.status, 400);
});

test("Missing Workers AI binding fails closed", async () => {
  const response = await invoke({
    includeAI: false
  });

  assert.equal(response.status, 503);
});

test("Missing rate limiter binding fails closed", async () => {
  const response = await invoke({
    includeLimiter: false
  });

  assert.equal(response.status, 503);
});

test("Future-issued Firebase token is rejected", async () => {
  const response = await invoke({
    token: makeToken({ iat: now + 120 })
  });

  assert.equal(response.status, 401);
});

test("Future authentication timestamp is rejected", async () => {
  const response = await invoke({
    token: makeToken({ auth_time: now + 120 })
  });

  assert.equal(response.status, 401);
});

test("Authentication time after token issue time is rejected", async () => {
  const response = await invoke({
    token: makeToken({ auth_time: now + 30 })
  });

  assert.equal(response.status, 401);
});

test("Token lifetime exceeding one hour is rejected", async () => {
  const response = await invoke({
    token: makeToken({ exp: now + 3700 })
  });

  assert.equal(response.status, 401);
});

test("Mismatched Firebase user ID is rejected", async () => {
  const response = await invoke({
    token: makeToken({ user_id: "different-user" })
  });

  assert.equal(response.status, 401);
});

test("Empty Firebase user ID is rejected", async () => {
  const response = await invoke({
    token: makeToken({ sub: "" })
  });

  assert.equal(response.status, 401);
});

test("Malformed JWT structure is rejected", async () => {
  const response = await invoke({
    token: "not.a.valid.jwt.structure"
  });

  assert.equal(response.status, 401);
});

test("Null rate limiter response fails safely with 503", async () => {
  const response = await invoke({
    limiter: async () => null
  });

  assert.equal(response.status, 503);
});

test("Rate limiter response without success fails safely with 503", async () => {
  const response = await invoke({
    limiter: async () => ({})
  });

  assert.equal(response.status, 503);
});

test("Unexpected normal AI response returns safe error", async () => {
  const originalError = console.error;
  console.error = () => {};

  try {
    const response = await invoke({
      aiRun: async () => ({ unexpected: true })
    });

    assert.equal(response.status, 502);
  } finally {
    console.error = originalError;
  }
});

test("Invalid AI streaming response returns HTTP 502", async () => {
  const originalError = console.error;
  console.error = () => {};

  try {
    const response = await invoke({
      path: "/v1/chat/stream",
      aiRun: async () => ({ unexpected: true })
    });

    assert.equal(response.status, 502);

    const data = await response.json();
    assert.equal(
      data.error,
      "The AI service could not complete this request. Please try again."
    );
  } finally {
    console.error = originalError;
  }
});

test("Stream read failure emits error without successful completion", async () => {
  const encoder = new TextEncoder();

  const aiRun = async () => {
    let sent = false;

    return new ReadableStream({
      pull(controller) {
        if (!sent) {
          sent = true;
          controller.enqueue(
            encoder.encode('data: {"response":"Partial response"}\n\n')
          );
          return;
        }

        controller.error(new Error("PRIVATE_STREAM_FAILURE"));
      }
    });
  };

  const response = await invoke({
    path: "/v1/chat/stream",
    aiRun
  });

  const output = await response.text();

  assert.equal(response.status, 200);
  assert.match(output, /Partial response/);
  assert.match(output, /"error":"AI streaming failed\."/);
  assert.doesNotMatch(output, /"done":true/);
  assert.doesNotMatch(output, /PRIVATE_STREAM_FAILURE/);
});

test("Client cancellation cancels the upstream AI stream", async () => {
  const encoder = new TextEncoder();
  let upstreamCancelled = false;

  const aiRun = async () =>
    new ReadableStream({
      start(controller) {
        controller.enqueue(
          encoder.encode('data: {"response":"First response"}\n\n')
        );
      },
      cancel() {
        upstreamCancelled = true;
      }
    });

  const response = await invoke({
    path: "/v1/chat/stream",
    aiRun
  });

  assert.equal(response.status, 200);

  const reader = response.body.getReader();
  const first = await reader.read();

  assert.equal(first.done, false);
  assert.match(
    new TextDecoder().decode(first.value),
    /First response/
  );

  await reader.cancel("Client disconnected");

  assert.equal(upstreamCancelled, true);
});

test("Streaming handles SSE data split across chunks", async () => {
  const encoder = new TextEncoder();

  const aiRun = async () =>
    new ReadableStream({
      start(controller) {
        controller.enqueue(encoder.encode('data: {"res'));
        controller.enqueue(encoder.encode('ponse":"Split '));
        controller.enqueue(encoder.encode('message"}\n\n'));
        controller.close();
      }
    });

  const response = await invoke({
    path: "/v1/chat/stream",
    aiRun
  });

  const output = await response.text();

  assert.equal(response.status, 200);
  assert.match(output, /Split message/);
  assert.match(output, /"done":true/);
});

test("JWT null header is rejected", async () => {
  const response = await invoke({
    token: makeRawToken(null, {
      aud: projectId,
      iss: `https://securetoken.google.com/${projectId}`,
      sub: "tiva-test-user",
      iat: now,
      auth_time: now,
      exp: now + 1800
    })
  });

  assert.equal(response.status, 401);
});

test("JWT array header is rejected", async () => {
  const response = await invoke({
    token: makeRawToken([], {
      aud: projectId,
      iss: `https://securetoken.google.com/${projectId}`,
      sub: "tiva-test-user",
      iat: now,
      auth_time: now,
      exp: now + 1800
    })
  });

  assert.equal(response.status, 401);
});

test("JWT primitive header is rejected", async () => {
  const response = await invoke({
    token: makeRawToken("invalid", {})
  });

  assert.equal(response.status, 401);
});

test("JWT null payload is rejected", async () => {
  const response = await invoke({
    token: makeRawToken({
      alg: "RS256",
      typ: "JWT",
      kid: "tiva-test-key"
    }, null)
  });

  assert.equal(response.status, 401);
});

test("JWT array payload is rejected", async () => {
  const response = await invoke({
    token: makeRawToken({
      alg: "RS256",
      typ: "JWT",
      kid: "tiva-test-key"
    }, [])
  });

  assert.equal(response.status, 401);
});

test("JWT primitive payload is rejected", async () => {
  const response = await invoke({
    token: makeRawToken({
      alg: "RS256",
      typ: "JWT",
      kid: "tiva-test-key"
    }, "invalid")
  });

  assert.equal(response.status, 401);
});
