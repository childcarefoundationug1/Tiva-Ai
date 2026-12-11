const API_URL = "https://api.tavily.com/search";

const MAX_QUERY_LENGTH = 200;
const MAX_RESULTS = 5;
const MAX_RESPONSE_BYTES = 512 * 1024;
const MAX_TITLE_LENGTH = 300;
const MAX_SNIPPET_LENGTH = 500;

function isPlainObject(value) {
  if (
    value === null ||
    typeof value !== "object" ||
    Array.isArray(value)
  ) {
    return false;
  }

  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function cleanText(value, maxLength) {
  if (typeof value !== "string") return "";

  return value
    .replace(/<[^>]*>/g, " ")
    .replace(/&nbsp;/gi, " ")
    .replace(/&amp;/gi, "&")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">")
    .replace(/&quot;/gi, '"')
    .replace(/&#39;/gi, "'")
    .replace(/[\u0000-\u001F\u007F]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, maxLength);
}

function isPrivateIpv4(hostname) {
  const parts = hostname.split(".");

  if (
    parts.length !== 4 ||
    !parts.every(part => /^\d{1,3}$/.test(part))
  ) {
    return false;
  }

  const octets = parts.map(Number);

  if (octets.some(value => value > 255)) return true;

  const [a, b] = octets;

  return (
    a === 0 ||
    a === 10 ||
    a === 127 ||
    a >= 224 ||
    (a === 169 && b === 254) ||
    (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && b === 168) ||
    (a === 100 && b >= 64 && b <= 127)
  );
}

function isSafeSourceUrl(value) {
  if (typeof value !== "string" || value.length > 2000) {
    return false;
  }

  try {
    const url = new URL(value);

    if (
      url.protocol !== "https:" ||
      !url.hostname ||
      url.username ||
      url.password ||
      url.port ||
      url.hostname.includes(":") ||
      !url.hostname.includes(".")
    ) {
      return false;
    }

    const hostname = url.hostname.toLowerCase();

    if (
      hostname === "localhost" ||
      hostname.endsWith(".localhost") ||
      hostname.endsWith(".local") ||
      hostname.endsWith(".internal") ||
      hostname.endsWith(".test") ||
      hostname.endsWith(".invalid") ||
      hostname.endsWith(".example") ||
      isPrivateIpv4(hostname)
    ) {
      return false;
    }

    return true;
  } catch {
    return false;
  }
}

async function readLimitedResponse(response, maxBytes) {
  const declaredLength = response.headers.get("content-length");

  if (declaredLength !== null) {
    const length = Number(declaredLength);

    if (!Number.isSafeInteger(length) || length < 0 || length > maxBytes) {
      throw new Error("Research provider response is too large.");
    }
  }

  if (!response.body) {
    throw new Error("Research provider returned an empty response.");
  }

  const reader = response.body.getReader();
  const chunks = [];
  let total = 0;

  try {
    while (true) {
      const { done, value } = await reader.read();

      if (done) break;

      total += value.byteLength;

      if (total > maxBytes) {
        await reader.cancel();
        throw new Error("Research provider response is too large.");
      }

      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const combined = new Uint8Array(total);
  let offset = 0;

  for (const chunk of chunks) {
    combined.set(chunk, offset);
    offset += chunk.byteLength;
  }

  return new TextDecoder().decode(combined);
}

export function createTavilyResearchTool({
  apiKey,
  fetchImpl = fetch,
  timeoutMs = 8000,
  maxResponseBytes = MAX_RESPONSE_BYTES
} = {}) {
  if (
    typeof apiKey !== "string" ||
    apiKey.trim().length === 0 ||
    apiKey.length > 500
  ) {
    throw new Error("A valid Tavily API key is required.");
  }

  if (typeof fetchImpl !== "function") {
    throw new Error("A valid research fetch implementation is required.");
  }

  if (
    !Number.isInteger(timeoutMs) ||
    timeoutMs < 100 ||
    timeoutMs > 15000
  ) {
    throw new Error("Invalid research timeout.");
  }

  if (
    !Number.isInteger(maxResponseBytes) ||
    maxResponseBytes < 1024 ||
    maxResponseBytes > MAX_RESPONSE_BYTES
  ) {
    throw new Error("Invalid research response-size limit.");
  }

  return async function webSearch(input) {
    if (
      !isPlainObject(input) ||
      Object.keys(input).length !== 1 ||
      typeof input.query !== "string"
    ) {
      throw new Error("Invalid web research request.");
    }

    const query = input.query.trim();

    if (
      query.length < 2 ||
      query.length > MAX_QUERY_LENGTH ||
      /[\u0000-\u001F\u007F]/.test(query) ||
      /^https?:\/\//i.test(query) ||
      /\b(?:localhost|127\.0\.0\.1|0\.0\.0\.0)\b/i.test(query)
    ) {
      throw new Error("Invalid web research query.");
    }

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), timeoutMs);

    try {
      const response = await fetchImpl(API_URL, {
        method: "POST",
        redirect: "error",
        signal: controller.signal,
        headers: {
          "Authorization": `Bearer ${apiKey}`,
          "Content-Type": "application/json",
          "Accept": "application/json"
        },
        body: JSON.stringify({
          query,
          search_depth: "advanced",
          max_results: MAX_RESULTS,
          include_answer: false,
          include_raw_content: false
        })
      });

      if (!response || typeof response.status !== "number") {
        throw new Error("Research provider returned an invalid response.");
      }

      if (!response.ok) {
        throw new Error("Research provider request failed.");
      }

      const contentType = response.headers.get("content-type") || "";

      if (!/^application\/json(?:\s*;|$)/i.test(contentType)) {
        throw new Error("Research provider returned an invalid response.");
      }

      const text = await readLimitedResponse(
        response,
        maxResponseBytes
      );

      let data;

      try {
        data = JSON.parse(text);
      } catch {
        throw new Error("Research provider returned invalid JSON.");
      }

      if (
        !isPlainObject(data) ||
        !Array.isArray(data.results)
      ) {
        throw new Error("Research provider returned invalid results.");
      }

      const results = [];

      for (const item of data.results) {
        if (results.length >= MAX_RESULTS) break;
        if (!isPlainObject(item)) continue;

        const title = cleanText(item.title, MAX_TITLE_LENGTH);
        const snippet = cleanText(item.content, MAX_SNIPPET_LENGTH);

        if (
          !title ||
          !snippet ||
          !isSafeSourceUrl(item.url)
        ) {
          continue;
        }

        const result = {
          title,
          snippet,
          url: item.url,
          provider: "web_search"
        };

        if (
          typeof item.published_date === "string" &&
          !Number.isNaN(Date.parse(item.published_date))
        ) {
          result.publishedAt = new Date(
            item.published_date
          ).toISOString();
        }

        results.push(result);
      }

      return {
        success: true,
        provider: "web_search",
        source: "web_search",
        results,
        notice: results.length
          ? "Results retrieved from Tavily web search."
          : "No usable web search results were returned."
      };
    } catch (error) {
      if (controller.signal.aborted) {
        throw new Error("Research provider request timed out.");
      }

      if (
        error instanceof Error &&
        [
          "Invalid web research request.",
          "Invalid web research query.",
          "Research provider request failed.",
          "Research provider returned an invalid response.",
          "Research provider returned invalid JSON.",
          "Research provider returned invalid results.",
          "Research provider response is too large.",
          "Research provider returned an empty response."
        ].includes(error.message)
      ) {
        throw error;
      }

      throw new Error("Web research is temporarily unavailable.");
    } finally {
      clearTimeout(timeout);
    }
  };
}
