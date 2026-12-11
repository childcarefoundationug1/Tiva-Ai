import test from "node:test";
import assert from "node:assert/strict";

import {
  createWorkersAiRunner
} from "../agent/workers-ai-runner.mjs";

const MODEL = "@cf/zai-org/glm-4.7-flash";

const options = {
  messages: [
    { role: "system", content: "Plan safely." },
    { role: "user", content: "Calculate 10 + 20." }
  ],
  max_completion_tokens: 4096,
  stream: false
};

test("Workers AI runner calls the Cloudflare binding", async () => {
  let receivedModel;
  let receivedOptions;

  const binding = {
    async run(model, requestOptions) {
      receivedModel = model;
      receivedOptions = requestOptions;

      return {
        response: '{"type":"final","answer":"30"}'
      };
    }
  };

  const runner = createWorkersAiRunner(binding);
  const result = await runner(MODEL, options);

  assert.equal(receivedModel, MODEL);
  assert.deepEqual(receivedOptions, options);
  assert.equal(
    result.response,
    '{"type":"final","answer":"30"}'
  );
});

test("Workers AI runner preserves choices-based responses", async () => {
  const expected = {
    choices: [{
      message: {
        content: '{"type":"final","answer":"Hello"}'
      }
    }]
  };

  const runner = createWorkersAiRunner({
    run: async () => expected
  });

  assert.equal(await runner(MODEL, options), expected);
});

test("Workers AI runner rejects a missing binding", () => {
  assert.throws(
    () => createWorkersAiRunner(null),
    /binding/
  );
});

test("Workers AI runner rejects a binding without run", () => {
  assert.throws(
    () => createWorkersAiRunner({}),
    /binding/
  );
});

test("Workers AI runner rejects an invalid model name", async () => {
  const runner = createWorkersAiRunner({
    run: async () => ({})
  });

  await assert.rejects(
    runner("", options),
    /model name/
  );
});

test("Workers AI runner rejects streaming requests", async () => {
  const runner = createWorkersAiRunner({
    run: async () => ({})
  });

  await assert.rejects(
    runner(MODEL, {
      ...options,
      stream: true
    }),
    /planning request/
  );
});

test("Workers AI runner rejects invalid messages", async () => {
  const runner = createWorkersAiRunner({
    run: async () => ({})
  });

  await assert.rejects(
    runner(MODEL, {
      ...options,
      messages: []
    }),
    /planning request/
  );
});

test("Workers AI runner rejects excessive token limits", async () => {
  const runner = createWorkersAiRunner({
    run: async () => ({})
  });

  await assert.rejects(
    runner(MODEL, {
      ...options,
      max_completion_tokens: 5000
    }),
    /planning request/
  );
});

test("Workers AI runner propagates binding errors", async () => {
  const runner = createWorkersAiRunner({
    run: async () => {
      throw new Error("Cloudflare inference unavailable.");
    }
  });

  await assert.rejects(
    runner(MODEL, options),
    /Cloudflare inference unavailable/
  );
});
