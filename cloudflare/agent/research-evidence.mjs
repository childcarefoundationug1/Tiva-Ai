const MAX_SOURCES = 20;
const MAX_TITLE_LENGTH = 300;
const MAX_SNIPPET_LENGTH = 500;
const MAX_URL_LENGTH = 2000;
const MAX_ANSWER_LENGTH = 12000;

const SUPPORTED_PROVIDERS = new Set([
  "wikipedia",
  "web_search",
  "news",
  "academic",
  "wikidata"
]);

function isPlainObject(value) {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return false;
  }

  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function isValidTimestamp(value) {
  return value === null ||
    (
      typeof value === "string" &&
      value.length <= 40 &&
      Number.isFinite(Date.parse(value))
    );
}

function isPrivateIPv4(hostname) {
  const parts = hostname.split(".");

  if (
    parts.length !== 4 ||
    !parts.every(part => /^(0|[1-9]\d{0,2})$/.test(part))
  ) {
    return false;
  }

  const octets = parts.map(Number);

  if (octets.some(part => part > 255)) {
    return false;
  }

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

function validateWikipediaUrl(value) {
  if (typeof value !== "string" || value.length > 500) {
    return false;
  }

  try {
    const url = new URL(value);

    if (
      url.protocol !== "https:" ||
      url.hostname !== "en.wikipedia.org" ||
      url.port !== "" ||
      url.username !== "" ||
      url.password !== "" ||
      url.pathname !== "/" ||
      url.hash !== "" ||
      [...url.searchParams.keys()].some(key => key !== "curid") ||
      url.searchParams.getAll("curid").length !== 1
    ) {
      return false;
    }

    const pageId = url.searchParams.get("curid");

    return (
      /^[1-9]\d*$/.test(pageId) &&
      Number.isSafeInteger(Number(pageId)) &&
      value === `https://en.wikipedia.org/?curid=${pageId}`
    );
  } catch {
    return false;
  }
}

function normalizeSourceUrl(value, provider) {
  if (
    typeof value !== "string" ||
    value.length === 0 ||
    value.length > MAX_URL_LENGTH
  ) {
    return null;
  }

  if (provider === "wikipedia") {
    return validateWikipediaUrl(value) ? value : null;
  }

  try {
    const url = new URL(value);
    const hostname = url.hostname.toLowerCase();

    if (
      url.protocol !== "https:" ||
      !hostname ||
      !hostname.includes(".") ||
      url.port !== "" ||
      url.username !== "" ||
      url.password !== "" ||
      hostname === "localhost" ||
      hostname.endsWith(".localhost") ||
      hostname.endsWith(".local") ||
      hostname.endsWith(".internal") ||
      hostname.endsWith(".test") ||
      hostname.endsWith(".invalid") ||
      hostname.endsWith(".example") ||
      hostname.includes(":") ||
      isPrivateIPv4(hostname)
    ) {
      return null;
    }

    url.hash = "";

    return url.href;
  } catch {
    return null;
  }
}

function inferProvider(source) {
  if (typeof source.provider === "string") {
    return source.provider;
  }

  // Backward compatibility for existing Wikipedia source records.
  if (validateWikipediaUrl(source.url)) {
    return "wikipedia";
  }

  return null;
}

function validateSourceCollection(sources) {
  if (!Array.isArray(sources) || sources.length > MAX_SOURCES) {
    throw new Error("Invalid research source collection.");
  }

  const seenIds = new Set();
  const seenUrls = new Set();

  return sources.map((source, index) => {
    if (!isPlainObject(source)) {
      throw new Error("Invalid research source collection.");
    }

    const provider = inferProvider(source);
    const url = normalizeSourceUrl(source.url, provider);

    if (
      source.id !== `S${index + 1}` ||
      !SUPPORTED_PROVIDERS.has(provider) ||
      typeof source.title !== "string" ||
      source.title.trim().length === 0 ||
      source.title.length > MAX_TITLE_LENGTH ||
      !url ||
      seenIds.has(source.id) ||
      seenUrls.has(url) ||
      (
        source.snippet !== undefined &&
        (
          typeof source.snippet !== "string" ||
          source.snippet.length > MAX_SNIPPET_LENGTH
        )
      ) ||
      (
        source.publishedAt !== undefined &&
        !isValidTimestamp(source.publishedAt)
      ) ||
      (
        source.retrievedAt !== undefined &&
        !isValidTimestamp(source.retrievedAt)
      )
    ) {
      throw new Error("Invalid research source collection.");
    }

    seenIds.add(source.id);
    seenUrls.add(url);

    const normalized = {
      id: source.id,
      title: source.title.trim(),
      url
    };

    // Preserve the original public Wikipedia source shape.
    if (provider !== "wikipedia") {
      normalized.provider = provider;
    }

    if (source.snippet !== undefined) {
      normalized.snippet = source.snippet;
    }

    if (source.publishedAt !== undefined) {
      normalized.publishedAt = source.publishedAt;
    }

    if (source.retrievedAt !== undefined) {
      normalized.retrievedAt = source.retrievedAt;
    }

    return normalized;
  });
}

function isResultProviderConsistent(result, provider) {
  if (
    result.provider !== undefined &&
    result.provider !== provider
  ) {
    return false;
  }

  if (result.source !== undefined) {
    const resultProvider = result.source === "Wikipedia"
      ? "wikipedia"
      : result.source;

    if (resultProvider !== provider) {
      return false;
    }
  }

  return true;
}

function resolveOutputProvider(output) {
  if (output.provider !== undefined) {
    if (!SUPPORTED_PROVIDERS.has(output.provider)) {
      return null;
    }

    if (
      output.source !== undefined &&
      output.source !== "Wikipedia" &&
      output.source !== output.provider
    ) {
      return null;
    }

    return output.provider;
  }

  return output.source === "Wikipedia" ? "wikipedia" : null;
}

export function prepareResearchEvidence(output, existingSources = []) {
  if (
    !isPlainObject(output) ||
    output.success !== true ||
    !Array.isArray(output.results) ||
    !Array.isArray(existingSources)
  ) {
    throw new Error("Invalid research evidence.");
  }

  const provider = resolveOutputProvider(output);

  if (!provider) {
    throw new Error("Invalid research evidence.");
  }

  if (existingSources.length > MAX_SOURCES) {
    throw new Error("Research evidence limit exceeded.");
  }

  const sources = validateSourceCollection(existingSources);
  const knownUrls = new Set(sources.map(source => source.url));
  const seenInBatch = new Set();
  const enrichedResults = [];

  for (const result of output.results) {
    if (
      !isPlainObject(result) ||
      !isResultProviderConsistent(result, provider)
    ) {
      throw new Error("Invalid research source record.");
    }

    const { title, snippet } = result;
    const url = normalizeSourceUrl(result.url, provider);

    if (
      typeof title !== "string" ||
      title.trim().length === 0 ||
      title.length > MAX_TITLE_LENGTH ||
      typeof snippet !== "string" ||
      snippet.trim().length === 0 ||
      snippet.length > MAX_SNIPPET_LENGTH ||
      !url ||
      (
        result.publishedAt !== undefined &&
        !isValidTimestamp(result.publishedAt)
      ) ||
      (
        result.retrievedAt !== undefined &&
        !isValidTimestamp(result.retrievedAt)
      )
    ) {
      throw new Error("Invalid research source record.");
    }

    if (seenInBatch.has(url)) {
      continue;
    }

    seenInBatch.add(url);

    if (knownUrls.has(url)) {
      const existing = sources.find(source => source.url === url);

      if (existing) {
        enrichedResults.push({
          title: existing.title,
          snippet: snippet.trim(),
          url,
          source: existing.provider === "wikipedia"
            ? "Wikipedia"
            : existing.provider,
          provider: existing.provider,
          sourceId: existing.id
        });
      }

      continue;
    }

    if (sources.length >= MAX_SOURCES) {
      throw new Error("Research evidence limit exceeded.");
    }

    const id = `S${sources.length + 1}`;
    const source = {
      id,
      title: title.trim(),
      url
    };

    if (provider !== "wikipedia") {
      source.provider = provider;
      source.snippet = snippet.trim();
    }

    if (result.publishedAt !== undefined) {
      source.publishedAt = result.publishedAt;
    }

    if (result.retrievedAt !== undefined) {
      source.retrievedAt = result.retrievedAt;
    }

    sources.push(source);
    knownUrls.add(url);

    enrichedResults.push({
      title: source.title,
      snippet: snippet.trim(),
      url,
      source: provider === "wikipedia" ? "Wikipedia" : provider,
      provider,
      sourceId: id
    });
  }

  return {
    output: {
      ...output,
      results: enrichedResults
    },
    sources
  };
}

function splitResearchSentences(answer) {
  const segments = [];
  let start = 0;

  for (let index = 0; index < answer.length; index += 1) {
    const character = answer[index];

    if (!".!?".includes(character)) {
      continue;
    }

    let boundary = index + 1;

    while (boundary < answer.length && /["')\]]/.test(answer[boundary])) {
      boundary += 1;
    }

    if (
      boundary < answer.length &&
      !/\s/.test(answer[boundary])
    ) {
      continue;
    }

    if (character === ".") {
      const prefix = answer.slice(start, index + 1);

      if (
        /(?:\b(?:Mr|Mrs|Ms|Dr|Prof|Sr|Jr|St|vs|etc|e\.g|i\.e))\.$/i.test(prefix.trim()) ||
        /\b[A-Z]\.$/.test(prefix.trim()) ||
        (/\d$/.test(answer[index - 1] || "") &&
         /^\d/.test(answer[boundary] || ""))
      ) {
        continue;
      }
    }

    segments.push(answer.slice(start, boundary));
    start = boundary;

    while (start < answer.length && /\s/.test(answer[start])) {
      start += 1;
    }

    index = start - 1;
  }

  if (start < answer.length) {
    segments.push(answer.slice(start));
  }

  return segments.flatMap(segment => segment.split(/\r?\n+/));
}

function isSubstantiveResearchSegment(segment) {
  const text = segment
    .replace(/^\s*(?:#{1,6}\s+|[-*+]\s+|\d+[.)]\s+)/, "")
    .replace(/\[(?:S[^\]]*)\]/gi, "")
    .replace(/[*_`>#~|]/g, "")
    .trim();

  return /[\p{L}\p{N}]/u.test(text);
}

function hasCitationAtEnd(segment) {
  const text = segment
    .trim()
    .replace(/(?:\*\*|__|[*_`])+$/, "")
    .replace(/[.!?]+["')]*$/, "")
    .trimEnd();

  return /(?:\s*\[S[1-9]\d*\])+$/.test(text);
}

export function verifyResearchCitations(answer, sources = []) {
  if (
    typeof answer !== "string" ||
    answer.length === 0 ||
    answer.length > MAX_ANSWER_LENGTH ||
    !Array.isArray(sources)
  ) {
    throw new Error("Invalid research answer.");
  }

  sources = validateSourceCollection(sources);

  if (sources.length === 0) {
    return {
      valid: true,
      citations: []
    };
  }

  const knownIds = new Set(sources.map(source => source.id));
  const matches = answer.match(/\[[^\]]*\]/g) || [];
  const citations = [];

  for (const match of matches) {
    if (/^\[S/i.test(match) && !/^\[S[1-9]\d*\]$/.test(match)) {
      return {
        valid: false,
        error: "Research answer contains a malformed source citation."
      };
    }

    if (!/^\[S[1-9]\d*\]$/.test(match)) {
      continue;
    }

    const id = match.slice(1, -1);

    if (!knownIds.has(id)) {
      return {
        valid: false,
        error: "Research answer contains an unsupported source citation."
      };
    }

    citations.push(id);
  }

  if (citations.length === 0) {
    return {
      valid: false,
      error: "Research answer is missing source citations."
    };
  }

  const segments = splitResearchSentences(answer)
    .filter(isSubstantiveResearchSegment);

  if (segments.length === 0) {
    return {
      valid: false,
      error: "Research answer is missing substantive cited content."
    };
  }

  for (const segment of segments) {
    if (!hasCitationAtEnd(segment)) {
      return {
        valid: false,
        error: "Every substantive research sentence must end with a source citation."
      };
    }
  }

  return {
    valid: true,
    citations: [...new Set(citations)]
  };
}
