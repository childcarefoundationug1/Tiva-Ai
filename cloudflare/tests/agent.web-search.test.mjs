import test from "node:test";
import assert from "node:assert/strict";

import {
  createTavilyResearchTool
} from "../agent/web-search.mjs";

const API_KEY = "test-tavily-key";

function makeResponse(data, options = {}) {
  return new Response(
    options.raw ?? JSON.stringify(data),
    {
      status: options.status ?? 200,
      headers: {
        "Content-Type": options.contentType ?? "application/json",
        ...(options.headers ?? {})
      }
    }
  );
}

function makeResult(overrides = {}) {
  return {
    title: "Artificial intelligence",
    content: "Artificial intelligence is a field of computer science.",
    url: "https://example.org/research",
    ...overrides
  };
}

test("Tavily sends a fixed authenticated search request", async () => {
  let receivedUrl;
  let receivedInit;

  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async (url, init) => {
      receivedUrl = url;
      receivedInit = init;

      return makeResponse({
        results: [makeResult()]
      });
    }
  });

  const result = await search({ query: "Artificial intelligence" });

  assert.equal(receivedUrl, "https://api.tavily.com/search");
  assert.equal(receivedInit.method, "POST");
  assert.equal(receivedInit.redirect, "error");
  assert.equal(
    receivedInit.headers.Authorization,
    `Bearer ${API_KEY}`
  );

  assert.deepEqual(JSON.parse(receivedInit.body), {
    query: "Artificial intelligence",
    search_depth: "advanced",
    max_results: 5,
    include_answer: false,
    include_raw_content: false
  });

  assert.equal(result.success, true);
  assert.equal(result.provider, "web_search");
  assert.equal(result.source, "web_search");
  assert.equal(result.results.length, 1);
  assert.equal(result.results[0].provider, "web_search");
});

test("Tavily normalizes results and publication dates", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async () => makeResponse({
      results: [
        makeResult({
          title: "<b>Research</b>",
          content: "Useful&nbsp;information &amp; findings",
          published_date: "2026-12-10"
        })
      ]
    })
  });

  const result = await search({ query: "Research topic" });

  assert.equal(result.results[0].title, "Research");
  assert.equal(
    result.results[0].snippet,
    "Useful information & findings"
  );
  assert.equal(
    result.results[0].publishedAt,
    "2026-12-10T00:00:00.000Z"
  );
});

test("Tavily limits output to five results", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async () => makeResponse({
      results: Array.from({ length: 8 }, (_, index) =>
        makeResult({
          title: `Result ${index + 1}`,
          url: `https://example.org/${index + 1}`
        })
      )
    })
  });

  const result = await search({ query: "Research topic" });

  assert.equal(result.results.length, 5);
});

test("Tavily rejects invalid API configuration", () => {
  assert.throws(
    () => createTavilyResearchTool(),
    /API key/
  );

  assert.throws(
    () => createTavilyResearchTool({
      apiKey: API_KEY,
      fetchImpl: "not-a-function"
    }),
    /fetch implementation/
  );

  assert.throws(
    () => createTavilyResearchTool({
      apiKey: API_KEY,
      timeoutMs: 50
    }),
    /timeout/
  );

  assert.throws(
    () => createTavilyResearchTool({
      apiKey: API_KEY,
      maxResponseBytes: 10
    }),
    /response-size/
  );
});

test("Tavily rejects invalid query inputs", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async () => {
      throw new Error("Network should not be called.");
    }
  });

  for (const input of [
    null,
    [],
    {},
    { query: "a" },
    { query: "https://example.org" },
    { query: "localhost" },
    { query: "research", extra: true },
    { query: "research\ninjection" }
  ]) {
    await assert.rejects(search(input), /Invalid web research/);
  }
});

test("Tavily rejects non-success HTTP responses safely", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async () =>
      makeResponse(
        { error: "PRIVATE_PROVIDER_DETAILS" },
        { status: 500 }
      )
  });

  await assert.rejects(
    search({ query: "Research topic" }),
    error => {
      assert.equal(error.message, "Research provider request failed.");
      assert.ok(!error.message.includes("PRIVATE_PROVIDER_DETAILS"));
      return true;
    }
  );
});

test("Tavily rejects non-JSON responses", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async () =>
      makeResponse({}, { contentType: "text/html" })
  });

  await assert.rejects(
    search({ query: "Research topic" }),
    /invalid response/
  );
});

test("Tavily rejects malformed JSON", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async () =>
      makeResponse({}, { raw: "{invalid" })
  });

  await assert.rejects(
    search({ query: "Research topic" }),
    /invalid JSON/
  );
});

test("Tavily rejects malformed result collections", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async () => makeResponse({
      results: "not-an-array"
    })
  });

  await assert.rejects(
    search({ query: "Research topic" }),
    /invalid results/
  );
});

test("Tavily excludes unsafe and malformed source URLs", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async () => makeResponse({
      results: [
        makeResult({ url: "http://example.org/insecure" }),
        makeResult({ url: "https://localhost/private" }),
        makeResult({ url: "https://127.0.0.1/private" }),
        makeResult({ url: "https://user:pass@example.org/private" }),
        makeResult({ url: "https://192.168.1.1/private" }),
        makeResult({ url: "not-a-url" }),
        makeResult()
      ]
    })
  });

  const result = await search({ query: "Research topic" });

  assert.equal(result.results.length, 1);
  assert.equal(result.results[0].url, "https://example.org/research");
});

test("Tavily enforces declared response-size limits", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    maxResponseBytes: 1024,
    fetchImpl: async () =>
      makeResponse({}, {
        headers: { "Content-Length": "2048" }
      })
  });

  await assert.rejects(
    search({ query: "Research topic" }),
    /too large/
  );
});

test("Tavily enforces streamed response-size limits", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    maxResponseBytes: 1024,
    fetchImpl: async () =>
      makeResponse({
        results: [makeResult({ content: "x".repeat(2000) })]
      })
  });

  await assert.rejects(
    search({ query: "Research topic" }),
    /too large/
  );
});

test("Tavily hides private network/provider exceptions", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async () => {
      throw new Error("PRIVATE_TAVILY_SECRET");
    }
  });

  await assert.rejects(
    search({ query: "Research topic" }),
    error => {
      assert.equal(
        error.message,
        "Web research is temporarily unavailable."
      );
      assert.ok(!error.message.includes("PRIVATE_TAVILY_SECRET"));
      return true;
    }
  );
});

test("Tavily reports an empty usable result set safely", async () => {
  const search = createTavilyResearchTool({
    apiKey: API_KEY,
    fetchImpl: async () => makeResponse({
      results: [
        makeResult({ title: "", url: "https://example.org" })
      ]
    })
  });

  const result = await search({ query: "Research topic" });

  assert.equal(result.success, true);
  assert.deepEqual(result.results, []);
});
