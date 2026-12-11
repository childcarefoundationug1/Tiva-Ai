const MAX_EXPRESSION_LENGTH = 256;
const MAX_TOKENS = 128;
const MAX_DEPTH = 32;

function tokenize(expression) {
  if (
    typeof expression !== "string" ||
    expression.length === 0 ||
    expression.length > MAX_EXPRESSION_LENGTH
  ) {
    throw new Error("Invalid calculator expression.");
  }

  const tokens = [];
  let position = 0;

  while (position < expression.length) {
    const remaining = expression.slice(position);

    const whitespace = remaining.match(/^\s+/);
    if (whitespace) {
      position += whitespace[0].length;
      continue;
    }

    const number = remaining.match(
      /^(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?/
    );

    if (number) {
      const value = Number(number[0]);

      if (!Number.isFinite(value)) {
        throw new Error("Invalid numeric value.");
      }

      tokens.push({ type: "number", value });
      position += number[0].length;
    } else {
      const character = remaining[0];

      if ("+-*/%^()".includes(character)) {
        tokens.push({ type: character });
        position += 1;
      } else {
        throw new Error("Unsupported calculator expression.");
      }
    }

    if (tokens.length > MAX_TOKENS) {
      throw new Error("Calculator expression is too complex.");
    }
  }

  return tokens;
}

function evaluate(expression) {
  const tokens = tokenize(expression);
  let position = 0;
  let depth = 0;

  function peek() {
    return tokens[position];
  }

  function consume(type) {
    if (!peek() || peek().type !== type) {
      throw new Error("Invalid calculator expression.");
    }

    return tokens[position++];
  }

  function checked(value) {
    if (!Number.isFinite(value)) {
      throw new Error("Calculation produced an invalid result.");
    }

    return value;
  }

  function primary() {
    depth += 1;

    if (depth > MAX_DEPTH) {
      throw new Error("Calculator expression is too deeply nested.");
    }

    try {
      if (peek()?.type === "number") {
        return consume("number").value;
      }

      if (peek()?.type === "(") {
        consume("(");
        const value = addition();
        consume(")");
        return value;
      }

      throw new Error("Expected a number or parenthesized expression.");
    } finally {
      depth -= 1;
    }
  }

  function power() {
    const base = primary();

    if (peek()?.type === "^") {
      consume("^");
      const exponent = unary();

      if (Math.abs(exponent) > 1000) {
        throw new Error("Exponent is outside the supported range.");
      }

      return checked(base ** exponent);
    }

    return base;
  }

  function unary() {
    if (peek()?.type === "+") {
      consume("+");
      return unary();
    }

    if (peek()?.type === "-") {
      consume("-");
      return -unary();
    }

    return power();
  }

  function multiplication() {
    let value = unary();

    while (peek() && ["*", "/", "%"].includes(peek().type)) {
      const operator = tokens[position++].type;
      const right = unary();

      if (
        (operator === "/" || operator === "%") &&
        right === 0
      ) {
        throw new Error("Division by zero is not allowed.");
      }

      if (operator === "*") value *= right;
      if (operator === "/") value /= right;
      if (operator === "%") value %= right;

      value = checked(value);
    }

    return value;
  }

  function addition() {
    let value = multiplication();

    while (peek() && ["+", "-"].includes(peek().type)) {
      const operator = tokens[position++].type;
      const right = multiplication();

      value = checked(
        operator === "+" ? value + right : value - right
      );
    }

    return value;
  }

  if (tokens.length === 0) {
    throw new Error("Calculator expression is empty.");
  }

  const result = addition();

  if (position !== tokens.length) {
    throw new Error("Unexpected content in calculator expression.");
  }

  return result;
}

export function createCalculatorTool() {
  return async (input) => {
    if (
      !input ||
      typeof input !== "object" ||
      Array.isArray(input) ||
      typeof input.expression !== "string"
    ) {
      throw new Error("Calculator requires an expression string.");
    }

    const result = evaluate(input.expression);

    return {
      expression: input.expression,
      result
    };
  };
}
