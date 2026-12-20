import test from "node:test";
import assert from "node:assert/strict";
import { createEquationSolverTool } from "../agent/equation-solver.mjs";

const solve = createEquationSolverTool();

test("solves a linear equation", async () => {
  const result = await solve({ a: 0, b: 2, c: -8 });
  assert.equal(result.type, "linear");
  assert.deepEqual(result.roots, [4]);
});

test("solves a quadratic equation with two real roots", async () => {
  const result = await solve({ a: 1, b: -5, c: 6 });
  assert.equal(result.type, "quadratic");
  assert.equal(result.discriminant, 1);
  assert.equal(result.nature, "two_distinct_real_roots");
  assert.deepEqual(result.roots, [2, 3]);
});

test("solves a quadratic equation with a repeated root", async () => {
  const result = await solve({ a: 1, b: -4, c: 4 });
  assert.equal(result.nature, "one_repeated_real_root");
  assert.deepEqual(result.roots, [2]);
});

test("returns complex roots when the discriminant is negative", async () => {
  const result = await solve({ a: 1, b: 0, c: 1 });
  assert.equal(result.nature, "two_complex_roots");
  assert.deepEqual(result.roots, [
    { real: 0, imaginary: 1 },
    { real: 0, imaginary: -1 }
  ]);
});

test("handles degenerate equations", async () => {
  assert.equal(
    (await solve({ a: 0, b: 0, c: 0 })).solution,
    "all_real_numbers"
  );
  assert.equal(
    (await solve({ a: 0, b: 0, c: 5 })).solution,
    "no_solution"
  );
});

test("rejects invalid coefficients", async () => {
  await assert.rejects(() => solve({ a: 1, b: "2", c: 3 }));
  await assert.rejects(() => solve({ a: 1, b: NaN, c: 3 }));
  await assert.rejects(() => solve(null));
});
