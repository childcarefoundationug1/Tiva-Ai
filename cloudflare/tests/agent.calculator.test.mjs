import test from "node:test";
import assert from "node:assert/strict";

import { createCalculatorTool } from "../agent/calculator.mjs";

const calculator = createCalculatorTool();

async function calculate(expression) {
  return calculator({ expression });
}

test("Calculator handles basic arithmetic", async () => {
  assert.equal((await calculate("250 * 40")).result, 10000);
  assert.equal((await calculate("100 + 25 - 10")).result, 115);
  assert.equal((await calculate("144 / 12")).result, 12);
});

test("Calculator respects operator precedence and parentheses", async () => {
  assert.equal((await calculate("2 + 3 * 4")).result, 14);
  assert.equal((await calculate("(2 + 3) * 4")).result, 20);
  assert.equal((await calculate("((10 + 5) * 2) / 3")).result, 10);
});

test("Calculator supports powers, negative numbers and modulo", async () => {
  assert.equal((await calculate("2 ^ 10")).result, 1024);
  assert.equal((await calculate("-5 + 12")).result, 7);
  assert.equal((await calculate("17 % 5")).result, 2);
});

test("Calculator supports decimal and scientific notation", async () => {
  assert.equal((await calculate("2.5 * 4")).result, 10);
  assert.equal((await calculate("1e3 + 25")).result, 1025);
});

test("Calculator rejects division and modulo by zero", async () => {
  await assert.rejects(calculate("10 / 0"), /Division by zero/);
  await assert.rejects(calculate("10 % 0"), /Division by zero/);
});

test("Calculator rejects arbitrary code and unsupported characters", async () => {
  await assert.rejects(calculate("process.exit()"), /Unsupported/);
  await assert.rejects(calculate("2 + alert(1)"), /Unsupported/);
});

test("Calculator rejects malformed expressions", async () => {
  await assert.rejects(calculate("2 +"), /Expected/);
  await assert.rejects(calculate("(2 + 3"), /Invalid/);
  await assert.rejects(calculate(""), /Invalid/);
});

test("Calculator rejects excessive expression length", async () => {
  await assert.rejects(
    calculate("1+".repeat(200)),
    /Invalid calculator expression/
  );
});

test("Calculator rejects invalid tool inputs", async () => {
  await assert.rejects(calculator(null), /expression string/);
  await assert.rejects(calculator({ expression: 25 }), /expression string/);
  await assert.rejects(calculator({ expression: ["2+2"] }), /expression string/);
});

test("Calculator rejects non-finite results", async () => {
  await assert.rejects(calculate("10 ^ 1000"), /invalid result|Exponent/);
});

test("Calculator follows conventional unary and exponent precedence", async () => {
  assert.equal((await calculate("-2^2")).result, -4);
  assert.equal((await calculate("(-2)^2")).result, 4);
  assert.equal((await calculate("2^3^2")).result, 512);
  assert.equal((await calculate("2^-2")).result, 0.25);
});
