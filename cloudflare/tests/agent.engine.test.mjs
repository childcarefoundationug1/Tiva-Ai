import test from "node:test";
import assert from "node:assert/strict";

import { createAgentEngine } from "../agent/engine.mjs";

test("Agent executes an authorized registered tool", async () => {
  const agent = createAgentEngine({
    tools: {
      calculate: async ({ a, b }) => a + b
    },
    authorize: async () => true
  });

  const result = await agent.execute({
    steps: [
      {
        tool: "calculate",
        input: { a: 10, b: 5 }
      }
    ]
  });

  assert.equal(result.success, true);
  assert.equal(result.stepsExecuted, 1);
  assert.equal(result.results[0].output, 15);
});

test("Agent denies tools without permission", async () => {
  let executed = false;

  const agent = createAgentEngine({
    tools: {
      dangerous: async () => {
        executed = true;
      }
    }
  });

  const result = await agent.execute({
    steps: [
      { tool: "dangerous", input: {} }
    ]
  });

  assert.equal(executed, false);
  assert.equal(result.success, false);
  assert.equal(result.results[0].error, "Permission denied.");
});

test("Agent rejects unregistered tools", async () => {
  const agent = createAgentEngine({
    authorize: async () => true
  });

  const result = await agent.execute({
    steps: [
      { tool: "unknown", input: {} }
    ]
  });

  assert.equal(result.success, false);
  assert.equal(result.results[0].error, "Tool is not registered.");
});

test("Agent continues safely after a tool failure", async () => {
  const agent = createAgentEngine({
    tools: {
      broken: async () => {
        throw new Error("Private internal error");
      },
      working: async () => "completed"
    },
    authorize: async () => true
  });

  const result = await agent.execute({
    steps: [
      { tool: "broken", input: {} },
      { tool: "working", input: {} }
    ]
  });

  assert.equal(result.success, false);
  assert.equal(result.stepsExecuted, 2);
  assert.equal(result.results[0].error, "Tool execution failed.");
  assert.equal(result.results[1].output, "completed");
});

test("Agent rejects plans exceeding the execution limit", async () => {
  const agent = createAgentEngine({
    maxSteps: 2,
    authorize: async () => true
  });

  await assert.rejects(
    agent.execute({
      steps: [
        { tool: "first", input: {} },
        { tool: "second", input: {} },
        { tool: "third", input: {} }
      ]
    }),
    /execution limit/
  );
});

test("Agent rejects malformed plans", async () => {
  const agent = createAgentEngine();

  await assert.rejects(
    agent.execute({ steps: "not-an-array" }),
    /Invalid agent plan/
  );
});

test("Agent fails closed when authorization throws", async () => {
  let executed = false;

  const agent = createAgentEngine({
    tools: {
      operation: async () => {
        executed = true;
      }
    },
    authorize: async () => {
      throw new Error("Authorization unavailable");
    }
  });

  const result = await agent.execute({
    steps: [
      { tool: "operation", input: {} }
    ]
  });

  assert.equal(executed, false);
  assert.equal(result.success, false);
  assert.equal(result.results[0].error, "Permission denied.");
});

test("Agent rejects invalid tool registrations", () => {
  assert.throws(
    () => createAgentEngine({
      tools: { InvalidName: async () => true }
    }),
    /Invalid registered agent tool/
  );
});
