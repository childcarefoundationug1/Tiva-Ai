import test from "node:test";
import assert from "node:assert/strict";
import { createStatisticsTool } from "../agent/statistics.mjs";

const statistics = createStatisticsTool();

test("statistics calculates descriptive measures", async () => {
  const result = await statistics({ values: [2, 4, 4, 4, 5, 5, 7, 9] });

  assert.equal(result.count, 8);
  assert.equal(result.sum, 40);
  assert.equal(result.mean, 5);
  assert.equal(result.median, 4.5);
  assert.deepEqual(result.modes, [4]);
  assert.equal(result.minimum, 2);
  assert.equal(result.maximum, 9);
  assert.equal(result.range, 7);
  assert.equal(result.populationVariance, 4);
  assert.equal(result.populationStandardDeviation, 2);
  assert.equal(result.sampleVariance, 32 / 7);
});

test("statistics supports multiple modes", async () => {
  const result = await statistics({ values: [1, 1, 2, 2, 3] });
  assert.deepEqual(result.modes, [1, 2]);
});

test("statistics returns no mode when all values occur once", async () => {
  const result = await statistics({ values: [3, 1, 2] });
  assert.deepEqual(result.modes, []);
});

test("statistics handles a single value", async () => {
  const result = await statistics({ values: [7] });
  assert.equal(result.mean, 7);
  assert.equal(result.sampleVariance, null);
  assert.equal(result.sampleStandardDeviation, null);
});

test("statistics rejects invalid or oversized input", async () => {
  await assert.rejects(() => statistics({ values: [] }));
  await assert.rejects(() => statistics({ values: [1, "2"] }));
  await assert.rejects(() => statistics({ values: [NaN] }));
  await assert.rejects(() => statistics({ values: Array(1001).fill(1) }));
  await assert.rejects(() => statistics(null));
});
