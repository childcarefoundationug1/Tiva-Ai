const DEFAULT_MAX_STEPS = 5;

function isPlainObject(value) {
  return value !== null &&
    typeof value === "object" &&
    !Array.isArray(value);
}

function validatePlan(plan, maxSteps) {
  if (!isPlainObject(plan) || !Array.isArray(plan.steps)) {
    throw new Error("Invalid agent plan.");
  }

  if (plan.steps.length > maxSteps) {
    throw new Error("Agent plan exceeds the execution limit.");
  }

  for (const step of plan.steps) {
    if (
      !isPlainObject(step) ||
      typeof step.tool !== "string" ||
      !/^[a-z][a-z0-9_]{0,63}$/.test(step.tool) ||
      !isPlainObject(step.input)
    ) {
      throw new Error("Invalid agent plan step.");
    }
  }

  return plan;
}

export function createAgentEngine({
  tools = {},
  authorize = async () => false,
  maxSteps = DEFAULT_MAX_STEPS
} = {}) {
  if (!isPlainObject(tools)) {
    throw new Error("Agent tools must be a plain object.");
  }

  if (
    !Number.isInteger(maxSteps) ||
    maxSteps < 1 ||
    maxSteps > 10
  ) {
    throw new Error("Invalid agent execution limit.");
  }

  for (const [name, tool] of Object.entries(tools)) {
    if (
      !/^[a-z][a-z0-9_]{0,63}$/.test(name) ||
      typeof tool !== "function"
    ) {
      throw new Error("Invalid registered agent tool.");
    }
  }

  if (typeof authorize !== "function") {
    throw new Error("Agent authorization handler must be a function.");
  }

  async function execute(plan, context = {}) {
    if (!isPlainObject(context)) {
      throw new Error("Invalid agent execution context.");
    }

    const validated = validatePlan(plan, maxSteps);
    const results = [];

    for (let index = 0; index < validated.steps.length; index++) {
      const step = validated.steps[index];
      const tool = tools[step.tool];

      if (!tool) {
        results.push({
          step: index + 1,
          tool: step.tool,
          success: false,
          error: "Tool is not registered."
        });
        continue;
      }

      let permitted = false;

      try {
        permitted = await authorize({
          tool: step.tool,
          input: step.input,
          context
        }) === true;
      } catch {
        permitted = false;
      }

      if (!permitted) {
        results.push({
          step: index + 1,
          tool: step.tool,
          success: false,
          error: "Permission denied."
        });
        continue;
      }

      try {
        const output = await tool(step.input, {
          userId: context.userId,
          requestId: context.requestId
        });

        results.push({
          step: index + 1,
          tool: step.tool,
          success: true,
          output
        });
      } catch {
        results.push({
          step: index + 1,
          tool: step.tool,
          success: false,
          error: "Tool execution failed."
        });
      }
    }

    return {
      success: results.every(result => result.success),
      stepsExecuted: results.length,
      results
    };
  }

  return Object.freeze({ execute });
}
