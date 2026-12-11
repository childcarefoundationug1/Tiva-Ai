import test from "node:test";
import assert from "node:assert/strict";

import {
  createWorkersAiRunner
} from "../agent/workers-ai-runner.mjs";

import {
  createAgentOrchestrator
} from "../agent/orchestrator.mjs";

const TEST_MODEL = "@cf/test/mock-model";

function createMockAiBinding(responses) {
  let callIndex = 0;
  const calls = [];

  return {
    calls,

    async run(model, options) {
      calls.push({ model, options });

      if (callIndex >= responses.length) {
        throw new Error("Unexpected mock AI request.");
      }

      const response = responses[callIndex++];

      return {
        response: JSON.stringify(response)
      };
    }
  };
}

test("Complete pipeline produces a direct final answer", async () => {
  const binding = createMockAiBinding([
    {
      type: "final",
      answer: "TIVA agent pipeline is working."
    }
  ]);

  const runModel = createWorkersAiRunner(binding);

  const agent = createAgentOrchestrator({
    runModel,
    model: TEST_MODEL
  });

  const result = await agent.run({
    messages: [
      { role: "user", content: "Test the TIVA agent pipeline." }
    ],
    context: {
      userId: "test-user",
      requestId: "pipeline-direct-test"
    }
  });

  assert.equal(result.success, true);
  assert.equal(
    result.answer,
    "TIVA agent pipeline is working."
  );
  assert.equal(result.rounds, 1);
  assert.equal(result.toolExecutions, 0);

  assert.equal(binding.calls.length, 1);
  assert.equal(binding.calls[0].model, TEST_MODEL);
  assert.equal(binding.calls[0].options.stream, false);
  assert.equal(binding.calls[0].options.max_completion_tokens, 4096);

  assert.match(
    binding.calls[0].options.messages[0].content,
    /internal planning component/
  );
});

test("Complete pipeline plans, authorizes and executes a tool", async () => {
  const binding = createMockAiBinding([
    {
      type: "tool_plan",
      steps: [
        {
          tool: "lookup",
          input: { query: "TIVA agent architecture" }
        }
      ]
    },
    {
      type: "final",
      answer: "The approved lookup completed successfully."
    }
  ]);

  const runModel = createWorkersAiRunner(binding);

  const executed = [];
  const authorized = [];

  const agent = createAgentOrchestrator({
    runModel,
    model: TEST_MODEL,

    tools: {
      lookup: async (input, context) => {
        executed.push({ input, context });

        return {
          found: input.query,
          source: "mock"
        };
      }
    },

    toolDescriptions: {
      lookup: "Looks up approved test information."
    },

    authorize: async request => {
      authorized.push(request);
      return request.tool === "lookup" &&
        request.context.userId === "test-user";
    }
  });

  const result = await agent.run({
    messages: [
      { role: "user", content: "Look up the TIVA agent architecture." }
    ],
    context: {
      userId: "test-user",
      requestId: "pipeline-tool-test"
    }
  });

  assert.equal(result.success, true);
  assert.equal(
    result.answer,
    "The approved lookup completed successfully."
  );
  assert.equal(result.rounds, 2);
  assert.equal(result.toolExecutions, 1);

  assert.equal(binding.calls.length, 2);
  assert.equal(authorized.length, 1);
  assert.equal(executed.length, 1);

  assert.equal(
    executed[0].input.query,
    "TIVA agent architecture"
  );

  assert.equal(executed[0].context.userId, "test-user");
  assert.equal(
    executed[0].context.requestId,
    "pipeline-tool-test"
  );

  assert.match(
    binding.calls[1].options.messages.at(-1).content,
    /UNTRUSTED TOOL OUTPUT/
  );

  assert.match(
    binding.calls[1].options.messages.at(-1).content,
    /TIVA agent architecture/
  );
});

test("Complete pipeline refuses an unauthorized tool", async () => {
  const binding = createMockAiBinding([
    {
      type: "tool_plan",
      steps: [
        {
          tool: "restricted",
          input: {}
        }
      ]
    },
    {
      type: "final",
      answer: "The restricted operation was not authorized."
    }
  ]);

  let executions = 0;

  const agent = createAgentOrchestrator({
    runModel: createWorkersAiRunner(binding),
    model: TEST_MODEL,

    tools: {
      restricted: async () => {
        executions++;
        return "secret";
      }
    },

    toolDescriptions: {
      restricted: "A restricted test operation."
    },

    authorize: async () => false
  });

  const result = await agent.run({
    messages: [
      { role: "user", content: "Try the restricted test operation." }
    ],
    context: {
      userId: "test-user",
      requestId: "pipeline-denial-test"
    }
  });

  assert.equal(result.success, true);
  assert.equal(result.toolExecutions, 1);
  assert.equal(executions, 0);
  assert.equal(result.results.length, 1);
  assert.equal(result.results[0].success, false);
  assert.equal(result.results[0].error, "Permission denied.");
  assert.equal(binding.calls.length, 2);
});
