import test from "node:test";
import assert from "node:assert/strict";

import { parsePlannerResponse } from "../agent/planner.mjs";

test("Planner accepts a valid final answer", () => {
  const result = parsePlannerResponse(JSON.stringify({
    type: "final",
    answer: "Hello from TIVA."
  }));

  assert.deepEqual(result, {
    type: "final",
    answer: "Hello from TIVA."
  });
});

test("Planner accepts a valid tool plan", () => {
  const result = parsePlannerResponse(JSON.stringify({
    type: "tool_plan",
    steps: [
      {
        tool: "calculate",
        input: {
          operation: "multiply",
          a: 250,
          b: 40
        }
      }
    ]
  }));

  assert.equal(result.type, "tool_plan");
  assert.equal(result.steps.length, 1);
  assert.equal(result.steps[0].tool, "calculate");
});

test("Planner rejects invalid JSON", () => {
  assert.throws(
    () => parsePlannerResponse("{invalid"),
    /valid JSON/
  );
});

test("Planner rejects unsupported response types", () => {
  assert.throws(
    () => parsePlannerResponse(JSON.stringify({
      type: "execute_code",
      code: "something"
    })),
    /Unsupported/
  );
});

test("Planner rejects empty final answers", () => {
  assert.throws(
    () => parsePlannerResponse(JSON.stringify({
      type: "final",
      answer: "   "
    })),
    /final answer/
  );
});

test("Planner rejects unexpected response properties", () => {
  assert.throws(
    () => parsePlannerResponse(JSON.stringify({
      type: "final",
      answer: "Hello",
      execute: true
    })),
    /final answer/
  );
});

test("Planner rejects empty tool plans", () => {
  assert.throws(
    () => parsePlannerResponse(JSON.stringify({
      type: "tool_plan",
      steps: []
    })),
    /tool execution plan/
  );
});

test("Planner rejects plans exceeding the execution limit", () => {
  assert.throws(
    () => parsePlannerResponse(JSON.stringify({
      type: "tool_plan",
      steps: [
        { tool: "first", input: {} },
        { tool: "second", input: {} },
        { tool: "third", input: {} }
      ]
    }), 2),
    /tool execution plan/
  );
});

test("Planner rejects invalid tool names", () => {
  assert.throws(
    () => parsePlannerResponse(JSON.stringify({
      type: "tool_plan",
      steps: [
        { tool: "RunCode", input: {} }
      ]
    })),
    /tool execution step/
  );
});

test("Planner rejects non-object tool inputs", () => {
  assert.throws(
    () => parsePlannerResponse(JSON.stringify({
      type: "tool_plan",
      steps: [
        { tool: "calculate", input: "250 * 40" }
      ]
    })),
    /tool execution step/
  );
});

test("Planner rejects oversized responses", () => {
  assert.throws(
    () => parsePlannerResponse(" ".repeat(32769)),
    /response length/
  );
});

test("Planner rejects invalid execution limits", () => {
  assert.throws(
    () => parsePlannerResponse(
      JSON.stringify({ type: "final", answer: "Hello" }),
      11
    ),
    /execution limit/
  );
});

test("Planner rejects oversized tool inputs", () => {
  assert.throws(
    () => parsePlannerResponse(JSON.stringify({
      type: "tool_plan",
      steps: [
        {
          tool: "inspect_file",
          input: { content: "x".repeat(9000) }
        }
      ]
    })),
    /size limit/
  );
});
