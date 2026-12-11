function isPlainObject(value) {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return false;
  }

  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

export function createWorkersAiRunner(aiBinding) {
  if (
    !aiBinding ||
    typeof aiBinding !== "object" ||
    typeof aiBinding.run !== "function"
  ) {
    throw new Error("A valid Cloudflare Workers AI binding is required.");
  }

  return async function runWorkersAi(model, options) {
    if (
      typeof model !== "string" ||
      model.trim().length === 0 ||
      model.length > 200
    ) {
      throw new Error("Invalid Workers AI model name.");
    }

    if (
      !isPlainObject(options) ||
      !Array.isArray(options.messages) ||
      options.messages.length === 0 ||
      options.messages.length > 100 ||
      options.stream !== false ||
      !Number.isInteger(options.max_completion_tokens) ||
      options.max_completion_tokens < 1 ||
      options.max_completion_tokens > 4096
    ) {
      throw new Error("Invalid Workers AI planning request.");
    }

    return aiBinding.run(model, {
      messages: options.messages,
      max_completion_tokens: options.max_completion_tokens,
      stream: false
    });
  };
}
