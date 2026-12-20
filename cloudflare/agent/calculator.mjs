const MAX_EXPRESSION_LENGTH = 256;
const MAX_TOKENS = 128;
const MAX_DEPTH = 32;
const MAX_EXPONENT = 1000;

const CONSTANTS = {
  pi: Math.PI,
  e: Math.E
};

const FUNCTIONS = {
  sqrt: { min: 1, max: 1, run: ([x]) => {
    if (x < 0) throw new Error("Square root requires a non-negative number.");
    return Math.sqrt(x);
  }},
  abs: { min: 1, max: 1, run: ([x]) => Math.abs(x) },
  sin: { min: 1, max: 1, run: ([x]) => Math.sin(x) },
  cos: { min: 1, max: 1, run: ([x]) => Math.cos(x) },
  tan: { min: 1, max: 1, run: ([x]) => Math.tan(x) },
  asin: { min: 1, max: 1, run: ([x]) => Math.asin(x) },
  acos: { min: 1, max: 1, run: ([x]) => Math.acos(x) },
  atan: { min: 1, max: 1, run: ([x]) => Math.atan(x) },
  ln: { min: 1, max: 1, run: ([x]) => {
    if (x <= 0) throw new Error("Natural logarithm requires a positive number.");
    return Math.log(x);
  }},
  log: { min: 1, max: 2, run: ([x, base = 10]) => {
    if (x <= 0 || base <= 0 || base === 1) {
      throw new Error("Invalid logarithm arguments.");
    }
    return Math.log(x) / Math.log(base);
  }},
  exp: { min: 1, max: 1, run: ([x]) => Math.exp(x) },
  floor: { min: 1, max: 1, run: ([x]) => Math.floor(x) },
  ceil: { min: 1, max: 1, run: ([x]) => Math.ceil(x) },
  round: { min: 1, max: 1, run: ([x]) => Math.round(x) },
  min: { min: 1, max: 32, run: values => Math.min(...values) },
  max: { min: 1, max: 32, run: values => Math.max(...values) }
};

function tokenize(expression) {
  if (
    typeof expression !== "string" ||
    expression.trim().length === 0 ||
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
      const identifier = remaining.match(/^[a-zA-Z]+/);

      if (identifier) {
        tokens.push({
          type: "identifier",
          value: identifier[0].toLowerCase()
        });
        position += identifier[0].length;
      } else {
        const character = remaining[0];

        if ("+-*/%^(),".includes(character)) {
          tokens.push({ type: character });
          position += 1;
        } else {
          throw new Error("Unsupported calculator expression.");
        }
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

  function nested(callback) {
    depth++;
    if (depth > MAX_DEPTH) {
      depth--;
      throw new Error("Calculator expression is too deeply nested.");
    }
    try {
      return callback();
    } finally {
      depth--;
    }
  }

  function primary() {
    return nested(() => {
      if (peek()?.type === "number") {
        return consume("number").value;
      }

      if (peek()?.type === "(") {
        consume("(");
        const value = addition();
        consume(")");
        return value;
      }

      if (peek()?.type === "identifier") {
        const name = consume("identifier").value;

        if (peek()?.type !== "(") {
          if (Object.hasOwn(CONSTANTS, name)) return CONSTANTS[name];
          throw new Error(`Unknown mathematical constant: ${name}`);
        }

        const fn = FUNCTIONS[name];
        if (!fn) throw new Error(`Unsupported mathematical function: ${name}`);

        consume("(");
        const args = [];

        if (peek()?.type !== ")") {
          args.push(addition());

          while (peek()?.type === ",") {
            consume(",");
            args.push(addition());
          }
        }

        consume(")");

        if (args.length < fn.min || args.length > fn.max) {
          throw new Error(`Invalid number of arguments for ${name}().`);
        }

        return checked(fn.run(args));
      }

      throw new Error("Expected a number, constant, function or parenthesized expression.");
    });
  }

  function power() {
    const base = primary();

    if (peek()?.type === "^") {
      consume("^");
      const exponent = unary();

      if (Math.abs(exponent) > MAX_EXPONENT) {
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

      if ((operator === "/" || operator === "%") && right === 0) {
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

      value = checked(operator === "+" ? value + right : value - right);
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

  return checked(result);
}

export function createCalculatorTool() {
  return async input => {
    if (
      !input ||
      typeof input !== "object" ||
      Array.isArray(input) ||
      typeof input.expression !== "string"
    ) {
      throw new Error("Calculator requires an expression string.");
    }

    return {
      expression: input.expression,
      result: evaluate(input.expression)
    };
  };
}
