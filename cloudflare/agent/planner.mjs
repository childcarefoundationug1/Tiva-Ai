const DEFAULT_MAX_STEPS = 5;
const MAX_RESPONSE_LENGTH = 32768;
const MAX_ANSWER_LENGTH = 12000;
const MAX_INPUT_LENGTH = 8192;

function isPlainObject(value) {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return false;
  }

  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function hasExactKeys(value, expected) {
  const actual = Object.keys(value);

  return actual.length === expected.length &&
    expected.every(key => Object.hasOwn(value, key));
}

export function parsePlannerResponse(
  raw,
  maxSteps = DEFAULT_MAX_STEPS
) {
  if (
    !Number.isInteger(maxSteps) ||
    maxSteps < 1 ||
    maxSteps > 10
  ) {
    throw new Error("Invalid planner execution limit.");
  }

  if (
    typeof raw !== "string" ||
    raw.length === 0 ||
    raw.length > MAX_RESPONSE_LENGTH
  ) {
    throw new Error("Invalid planner response length.");
  }

  let response;

  try {
    response = JSON.parse(raw);
  } catch {
    throw new Error("Planner response must contain valid JSON.");
  }

  if (!isPlainObject(response) || typeof response.type !== "string") {
    throw new Error("Invalid planner response.");
  }

  if (response.type === "final") {
    if (
      !hasExactKeys(response, ["type", "answer"]) ||
      typeof response.answer !== "string" ||
      response.answer.trim().length === 0 ||
      response.answer.length > MAX_ANSWER_LENGTH
    ) {
      throw new Error("Invalid final answer.");
    }

    return {
      type: "final",
      answer: response.answer.trim()
    };
  }

  if (response.type === "tool_plan") {
    if (
      !hasExactKeys(response, ["type", "steps"]) ||
      !Array.isArray(response.steps) ||
      response.steps.length === 0 ||
      response.steps.length > maxSteps
    ) {
      throw new Error("Invalid tool execution plan.");
    }

    const steps = response.steps.map(step => {
      if (
        !isPlainObject(step) ||
        !hasExactKeys(step, ["tool", "input"]) ||
        typeof step.tool !== "string" ||
        !/^[a-z][a-z0-9_]{0,63}$/.test(step.tool) ||
        !isPlainObject(step.input)
      ) {
        throw new Error("Invalid tool execution step.");
      }

      let serialized;

      try {
        serialized = JSON.stringify(step.input);
      } catch {
        throw new Error("Invalid tool input.");
      }

      if (
        typeof serialized !== "string" ||
        serialized.length > MAX_INPUT_LENGTH
      ) {
        throw new Error("Tool input exceeds the size limit.");
      }

      return {
        tool: step.tool,
        input: step.input
      };
    });

    return {
      type: "tool_plan",
      steps
    };
  }

  throw new Error("Unsupported planner response type.");
}
