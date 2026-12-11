import test from "node:test";
import assert from "node:assert/strict";

import {
  prepareResearchEvidence,
  verifyResearchCitations
} from "../agent/research-evidence.mjs";

function makeOutput(results = []) {
  return {
    success: true,
    source: "Wikipedia",
    results
  };
}

function makeResult(pageId, overrides = {}) {
  return {
    title: `Article ${pageId}`,
    snippet: `Research information for article ${pageId}.`,
    url: `https://en.wikipedia.org/?curid=${pageId}`,
    ...overrides
  };
}

test("Assigns stable source IDs to valid Wikipedia results", () => {
  const result = prepareResearchEvidence(
    makeOutput([makeResult(123), makeResult(456)])
  );

  assert.deepEqual(
    result.sources.map(source => source.id),
    ["S1", "S2"]
  );

  assert.equal(result.output.results[0].sourceId, "S1");
  assert.equal(result.output.results[1].sourceId, "S2");
  assert.equal(result.sources[0].title, "Article 123");
});

test("Deduplicates repeated source URLs", () => {
  const result = prepareResearchEvidence(
    makeOutput([
      makeResult(123),
      makeResult(123, { title: "Duplicate article" })
    ])
  );

  assert.equal(result.sources.length, 1);
  assert.equal(result.output.results.length, 1);
  assert.equal(result.output.results[0].sourceId, "S1");
});

test("Preserves source IDs across separate research results", () => {
  const first = prepareResearchEvidence(
    makeOutput([makeResult(123)])
  );

  const second = prepareResearchEvidence(
    makeOutput([makeResult(456)]),
    first.sources
  );

  assert.deepEqual(
    second.sources.map(source => source.id),
    ["S1", "S2"]
  );

  assert.equal(second.output.results[0].sourceId, "S2");
});

test("Rejects non-Wikipedia and arbitrary source URLs", () => {
  for (const url of [
    "https://example.com/article",
    "http://en.wikipedia.org/?curid=123",
    "https://en.wikipedia.org.evil.example/?curid=123",
    "https://en.wikipedia.org@evil.example/?curid=123",
    "https://en.wikipedia.org/wiki/Article",
    "https://en.wikipedia.org/?curid=0",
    "https://en.wikipedia.org/?curid=123&curid=456",
    "https://en.wikipedia.org/?curid=%31%32%33",
    "https://EN.wikipedia.org/?curid=123",
    "https://en.wikipedia.org:443/?curid=123",
    "https://en.wikipedia.org/?curid=123&"
  ]) {
    assert.throws(
      () => prepareResearchEvidence(
        makeOutput([makeResult(123, { url })])
      ),
      /Invalid research source/
    );
  }
});

test("Rejects empty or oversized source titles", () => {
  for (const title of ["", "   ", "A".repeat(301)]) {
    assert.throws(
      () => prepareResearchEvidence(
        makeOutput([makeResult(123, { title })])
      ),
      /Invalid research source/
    );
  }
});

test("Rejects empty or oversized source snippets", () => {
  for (const snippet of ["", "   ", "A".repeat(501)]) {
    assert.throws(
      () => prepareResearchEvidence(
        makeOutput([makeResult(123, { snippet })])
      ),
      /Invalid research source/
    );
  }
});

test("Rejects malformed evidence records", () => {
  assert.throws(
    () => prepareResearchEvidence({ success: true, results: [] }),
    /Invalid research evidence/
  );

  assert.throws(
    () => prepareResearchEvidence(makeOutput(["not-an-object"])),
    /Invalid research source/
  );

  assert.throws(
    () => prepareResearchEvidence(makeOutput([{
      title: "Missing URL",
      snippet: "A valid-looking snippet."
    }])),
    /Invalid research source/
  );
});

test("Enforces the maximum of twenty unique sources", () => {
  const results = Array.from(
    { length: 21 },
    (_, index) => makeResult(index + 1)
  );

  assert.throws(
    () => prepareResearchEvidence(makeOutput(results)),
    /evidence limit/
  );
});

test("Accepts citations that reference retrieved sources", () => {
  const sources = [
    { id: "S1", title: "Article 123", url: "https://en.wikipedia.org/?curid=123" },
    { id: "S2", title: "Article 456", url: "https://en.wikipedia.org/?curid=456" }
  ];

  const result = verifyResearchCitations(
    "The first finding is supported by [S1], and the second by [S2].",
    sources
  );

  assert.equal(result.valid, true);
  assert.deepEqual(result.citations, ["S1", "S2"]);
});

test("Rejects citations that reference unknown sources", () => {
  const result = verifyResearchCitations(
    "This claim is supported by [S3].",
    [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
  );

  assert.equal(result.valid, false);
  assert.match(result.error, /unsupported source citation/);
});

test("Requires a citation when research evidence is available", () => {
  const result = verifyResearchCitations(
    "Here is an uncited research answer.",
    [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
  );

  assert.equal(result.valid, false);
  assert.match(result.error, /missing source citations/);
});

test("Allows ordinary answers when no research sources exist", () => {
  assert.deepEqual(
    verifyResearchCitations("Hello! I am TIVA.", []),
    { valid: true, citations: [] }
  );
});

test("Rejects malformed citation-like references", () => {
  const result = verifyResearchCitations(
    "This claim cites [S0].",
    [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
  );

  assert.equal(result.valid, false);
  assert.match(result.error, /malformed source citation/);
});

test("Rejects invalid answer inputs", () => {
  assert.throws(
    () => verifyResearchCitations("", []),
    /Invalid research answer/
  );

  assert.throws(
    () => verifyResearchCitations("A".repeat(12001), []),
    /Invalid research answer/
  );

  assert.throws(
    () => verifyResearchCitations("Answer", {}),
    /Invalid research answer/
  );
});

test("Rejects duplicate IDs in existing research sources", () => {
  const existing = [
    { id: "S1", title: "Article 1", url: "https://en.wikipedia.org/?curid=123" },
    { id: "S1", title: "Article 2", url: "https://en.wikipedia.org/?curid=456" }
  ];

  assert.throws(
    () => prepareResearchEvidence(makeOutput([]), existing),
    /Invalid research source collection/
  );
});

test("Rejects non-sequential existing source IDs", () => {
  const existing = [
    { id: "S2", title: "Article 1", url: "https://en.wikipedia.org/?curid=123" }
  ];

  assert.throws(
    () => prepareResearchEvidence(makeOutput([]), existing),
    /Invalid research source collection/
  );
});

test("Rejects duplicate URLs in existing research sources", () => {
  const existing = [
    { id: "S1", title: "Article 1", url: "https://en.wikipedia.org/?curid=123" },
    { id: "S2", title: "Article 2", url: "https://en.wikipedia.org/?curid=123" }
  ];

  assert.throws(
    () => prepareResearchEvidence(makeOutput([]), existing),
    /Invalid research source collection/
  );
});

test("Rejects invalid titles in existing research sources", () => {
  for (const title of ["", "   ", "A".repeat(301)]) {
    const existing = [
      {
        id: "S1",
        title,
        url: "https://en.wikipedia.org/?curid=123"
      }
    ];

    assert.throws(
      () => prepareResearchEvidence(makeOutput([]), existing),
      /Invalid research source collection/
    );
  }
});

test("Citation verification rejects malformed source collections", () => {
  const malformedSources = [
    [{ id: "S2", title: "Article", url: "https://en.wikipedia.org/?curid=123" }],
    [{ id: "S1", title: " ", url: "https://en.wikipedia.org/?curid=123" }],
    [{ id: "S1", title: "Article", url: "https://example.com/article" }],
    [
      { id: "S1", title: "Article 1", url: "https://en.wikipedia.org/?curid=123" },
      { id: "S2", title: "Article 2", url: "https://en.wikipedia.org/?curid=123" }
    ]
  ];

  for (const sources of malformedSources) {
    assert.throws(
      () => verifyResearchCitations("Finding [S1].", sources),
      /Invalid research source collection/
    );
  }
});

test("Citation verification enforces the source limit", () => {
  const sources = Array.from({ length: 21 }, (_, index) => ({
    id: `S${index + 1}`,
    title: `Article ${index + 1}`,
    url: `https://en.wikipedia.org/?curid=${index + 1}`
  }));

  assert.throws(
    () => verifyResearchCitations("Finding [S1].", sources),
    /Invalid research source collection/
  );
});

test("Rejects an uncited sentence after a cited sentence", () => {
  const result = verifyResearchCitations(
    "The first finding is supported by [S1]. A second factual claim has no citation.",
    [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
  );

  assert.equal(result.valid, false);
  assert.match(result.error, /every substantive research sentence/i);
});

test("Rejects a citation placed before the end of its sentence", () => {
  const result = verifyResearchCitations(
    "The finding [S1] is important.",
    [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
  );

  assert.equal(result.valid, false);
  assert.match(result.error, /every substantive research sentence/i);
});

test("Accepts separately cited research sentences", () => {
  const result = verifyResearchCitations(
    "The first finding is supported by [S1].\nThe second finding is supported by [S2].",
    [
      { id: "S1", title: "Article 1", url: "https://en.wikipedia.org/?curid=123" },
      { id: "S2", title: "Article 2", url: "https://en.wikipedia.org/?curid=456" }
    ]
  );

  assert.equal(result.valid, true);
  assert.deepEqual(result.citations, ["S1", "S2"]);
});

test("Rejects malformed source citation references", () => {
  for (const reference of ["[S0]", "[S01]", "[S1, S2]", "[Sabc]"]) {
    const result = verifyResearchCitations(
      `This finding cites ${reference}.`,
      [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
    );

    assert.equal(result.valid, false, reference);
    assert.match(result.error, /malformed source citation/i);
  }
});

test("Rejects an uncited factual line in a research answer", () => {
  const result = verifyResearchCitations(
    "The first finding is supported by [S1].\n- Another factual finding without a citation.",
    [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
  );

  assert.equal(result.valid, false);
  assert.match(result.error, /every substantive research sentence/i);
});

test("Rejects an answer with a citation only at the very end", () => {
  const result = verifyResearchCitations(
    "The first finding is factual. The second finding is also factual. [S1]",
    [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
  );

  assert.equal(result.valid, false);
  assert.match(result.error, /every substantive research sentence/i);
});

test("Accepts abbreviations and decimal numbers in cited sentences", () => {
  const result = verifyResearchCitations(
    "Dr. Smith reported a measurement of 3.14 units [S1].",
    [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
  );

  assert.equal(result.valid, true);
  assert.deepEqual(result.citations, ["S1"]);
});

test("Accepts cited Markdown bold and bullet sentences", () => {
  const result = verifyResearchCitations(
    "**The first finding is supported by [S1].**\n- The second finding is supported by [S1].",
    [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
  );

  assert.equal(result.valid, true);
  assert.deepEqual(result.citations, ["S1"]);
});

test("Still rejects an uncited sentence after an abbreviation", () => {
  const result = verifyResearchCitations(
    "Dr. Smith published the first finding [S1]. A second finding is unsupported.",
    [{ id: "S1", title: "Article", url: "https://en.wikipedia.org/?curid=123" }]
  );

  assert.equal(result.valid, false);
  assert.match(result.error, /every substantive research sentence/i);
});
