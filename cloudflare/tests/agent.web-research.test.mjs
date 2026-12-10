import test from "node:test";
import assert from "node:assert/strict";

import {
  createWikimediaResearchTool
} from "../agent/web-research.mjs";

function mockResponse(data, options = {}) {
  const raw = typeof data === "string"
    ? data
    : JSON.stringify(data);

  const bytes = new TextEncoder().encode(raw);

  return {
    ok: options.ok ?? true,
    headers: new Headers({
      "content-type": options.contentType ?? "application/json",
      "content-length": String(bytes.byteLength)
    }),
    body: new ReadableStream({
      start(controller) {
        controller.enqueue(bytes);
        controller.close();
      }
    })
  };
}

test("Search uses the fixed Wikipedia API and returns bounded results", async () => {
  let requestedUrl;
  let requestedOptions;

  const search = createWikimediaResearchTool({
    fetchImpl: async (url, options) => {
      requestedUrl = url;
      requestedOptions = options;

      return mockResponse({
        query: {
          search: [
            {
              pageid: 123,
              title: "Artificial intelligence",
              snippet: "A field of <b>computer science</b>."
            }
          ]
        }
      });
    }
  });

  const result = await search({
    query: "artificial intelligence"
  });

  const url = new URL(requestedUrl);

  assert.equal(url.origin, "https://en.wikipedia.org");
  assert.equal(url.pathname, "/w/api.php");
  assert.equal(url.searchParams.get("srsearch"), "artificial intelligence");
  assert.equal(requestedOptions.method, "GET");
  assert.equal(requestedOptions.redirect, "error");

  assert.equal(result.success, true);
  assert.equal(result.results.length, 1);
  assert.equal(result.results[0].title, "Artificial intelligence");
  assert.equal(
    result.results[0].snippet,
    "A field of computer science."
  );
  assert.equal(
    result.results[0].url,
    "https://en.wikipedia.org/?curid=123"
  );
});

test("Rejects arbitrary URL and unsupported input fields", async () => {
  const search = createWikimediaResearchTool({
    fetchImpl: async () => {
      throw new Error("Fetch must not execute.");
    }
  });

  await assert.rejects(
    search({ query: "test", url: "https://example.com" }),
    /Only a search query/
  );

  await assert.rejects(
    search({ query: "https://example.com" }),
    /The research query is invalid/
  );
});

test("Rejects short, oversized and control-character queries", async () => {
  const search = createWikimediaResearchTool();

  await assert.rejects(search({ query: "a" }));
  await assert.rejects(search({ query: "x".repeat(201) }));
  await assert.rejects(search({ query: "hello\nworld" }));
});

test("Rejects non-object input", async () => {
  const search = createWikimediaResearchTool();

  await assert.rejects(search(null));
  await assert.rejects(search("hello"));
  await assert.rejects(search([]));
});

test("Rejects unsuccessful provider responses", async () => {
  const search = createWikimediaResearchTool({
    fetchImpl: async () => mockResponse({}, { ok: false })
  });

  await assert.rejects(
    search({ query: "TIVA AI" }),
    /provider request failed/
  );
});

test("Rejects non-JSON provider responses", async () => {
  const search = createWikimediaResearchTool({
    fetchImpl: async () => mockResponse("<html>invalid</html>", {
      contentType: "text/html"
    })
  });

  await assert.rejects(
    search({ query: "TIVA AI" }),
    /unsupported response/
  );
});

test("Rejects oversized provider responses", async () => {
  const search = createWikimediaResearchTool({
    maxResponseBytes: 1024,
    fetchImpl: async () => mockResponse("x".repeat(2048))
  });

  await assert.rejects(
    search({ query: "TIVA AI" }),
    /size limit/
  );
});

test("Rejects malformed provider JSON", async () => {
  const search = createWikimediaResearchTool({
    fetchImpl: async () => mockResponse("{invalid")
  });

  await assert.rejects(
    search({ query: "TIVA AI" }),
    /invalid JSON/
  );
});

test("Limits results and sanitizes HTML in snippets", async () => {
  const search = createWikimediaResearchTool({
    fetchImpl: async () => mockResponse({
      query: {
        search: Array.from({ length: 10 }, (_, index) => ({
          pageid: index + 1,
          title: `Result ${index + 1}`,
          snippet: "<script>alert('test')</script>Safe &amp; useful"
        }))
      }
    })
  });

  const result = await search({ query: "TIVA AI" });

  assert.equal(result.results.length, 5);
  assert.equal(
    result.results[0].snippet,
    "Safe & useful"
  );
});

test("Rejects invalid page identifiers", async () => {
  const search = createWikimediaResearchTool({
    fetchImpl: async () => mockResponse({
      query: {
        search: [
          { pageid: -1, title: "Invalid" },
          { pageid: "not-a-number", title: "Invalid" }
        ]
      }
    })
  });

  const result = await search({ query: "TIVA AI" });

  assert.deepEqual(result.results, []);
});

test("Rejects invalid timeout configuration", () => {
  assert.throws(
    () => createWikimediaResearchTool({ timeoutMs: 0 }),
    /timeout/
  );

  assert.throws(
    () => createWikimediaResearchTool({ timeoutMs: 20000 }),
    /timeout/
  );
});

test("Rejects invalid response size configuration", () => {
  assert.throws(
    () => createWikimediaResearchTool({ maxResponseBytes: 100 }),
    /response limit/
  );
});

test("Provider failures do not leak provider response content", async () => {
  const search = createWikimediaResearchTool({
    fetchImpl: async () => {
      throw new Error("PRIVATE_PROVIDER_DETAILS");
    }
  });

  await assert.rejects(
    search({ query: "TIVA AI" }),
    error => {
      assert.doesNotMatch(error.message, /PRIVATE_PROVIDER_DETAILS/);
      return true;
    }
  );
});

test("Enforces response size while reading streamed data", async () => {
  let streamCanceled = false;

  const search = createWikimediaResearchTool({
    maxResponseBytes: 1024,
    fetchImpl: async () => ({
      ok: true,
      headers: new Headers({
        "content-type": "application/json",
        "content-length": "10"
      }),
      body: new ReadableStream({
        start(controller) {
          controller.enqueue(new Uint8Array(2048));
        },
        cancel() {
          streamCanceled = true;
        }
      })
    })
  });

  await assert.rejects(
    search({ query: "TIVA AI" }),
    /size limit/
  );

  assert.equal(streamCanceled, true);
});
