function isPlainObject(value) {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return false;
  }

  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

export function createWorkersAiStreamingRunner(aiBinding) {
  if (
    !aiBinding ||
    typeof aiBinding !== "object" ||
    typeof aiBinding.run !== "function"
  ) {
    throw new Error("A valid Cloudflare Workers AI binding is required.");
  }

  return async function runWorkersAiStream(model, options) {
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
      options.messages.length > 101 ||
      options.stream !== true ||
      !Number.isInteger(options.max_completion_tokens) ||
      options.max_completion_tokens < 1 ||
      options.max_completion_tokens > 4096
    ) {
      throw new Error("Invalid Workers AI streaming request.");
    }

    return aiBinding.run(model, {
      messages: options.messages,
      max_completion_tokens: options.max_completion_tokens,
      stream: true
    });
  };
}
