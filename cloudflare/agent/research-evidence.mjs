const MAX_SOURCES = 20;
const MAX_TITLE_LENGTH = 300;
const MAX_SNIPPET_LENGTH = 500;
const MAX_ANSWER_LENGTH = 12000;

function isPlainObject(value) {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return false;
  }

  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function validateSourceCollection(sources) {
  if (!Array.isArray(sources) || sources.length > MAX_SOURCES) {
    throw new Error("Invalid research source collection.");
  }

  const seenIds = new Set();
  const seenUrls = new Set();

  return sources.map((source, index) => {
    if (
      !isPlainObject(source) ||
      source.id !== `S${index + 1}` ||
      typeof source.title !== "string" ||
      source.title.trim().length === 0 ||
      source.title.length > MAX_TITLE_LENGTH ||
      typeof source.url !== "string" ||
      !validateWikipediaUrl(source.url) ||
      seenIds.has(source.id) ||
      seenUrls.has(source.url)
    ) {
      throw new Error("Invalid research source collection.");
    }

    seenIds.add(source.id);
    seenUrls.add(source.url);

    return {
      id: source.id,
      title: source.title,
      url: source.url
    };
  });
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

export function prepareResearchEvidence(output, existingSources = []) {
  if (
    !isPlainObject(output) ||
    output.success !== true ||
    output.source !== "Wikipedia" ||
    !Array.isArray(output.results) ||
    !Array.isArray(existingSources)
  ) {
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
    if (!isPlainObject(result)) {
      throw new Error("Invalid research source record.");
    }

    const { title, snippet, url } = result;

    if (
      typeof title !== "string" ||
      title.trim().length === 0 ||
      title.length > MAX_TITLE_LENGTH ||
      typeof snippet !== "string" ||
      snippet.trim().length === 0 ||
      snippet.length > MAX_SNIPPET_LENGTH ||
      !validateWikipediaUrl(url)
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
          source: "Wikipedia",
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

    sources.push(source);
    knownUrls.add(url);

    enrichedResults.push({
      title: source.title,
      snippet: snippet.trim(),
      url,
      source: "Wikipedia",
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
