function finiteNumber(value, name) {
  if (typeof value !== "number" || !Number.isFinite(value)) {
    throw new Error(`${name} must be a finite number.`);
  }
  return value;
}

export function createEquationSolverTool() {
  return async input => {
    if (!input || typeof input !== "object" || Array.isArray(input)) {
      throw new Error("Equation solver requires an object of coefficients.");
    }

    const a = finiteNumber(input.a, "Coefficient a");
    const b = finiteNumber(input.b, "Coefficient b");
    const c = finiteNumber(input.c, "Coefficient c");

    if (a === 0) {
      if (b === 0) {
        return {
          type: "degenerate",
          solution: c === 0 ? "all_real_numbers" : "no_solution",
          message: c === 0
            ? "Every real number satisfies the equation."
            : "The equation has no solution."
        };
      }

      const root = -c / b;

      if (!Number.isFinite(root)) {
        throw new Error("Equation solution exceeds the supported numeric range.");
      }

      return {
        type: "linear",
        equation: `${b}x + ${c} = 0`,
        roots: [root],
        discriminant: null
      };
    }

    const discriminant = b * b - 4 * a * c;

    if (!Number.isFinite(discriminant)) {
      throw new Error("Equation coefficients exceed the supported numeric range.");
    }

    if (discriminant < 0) {
      const rawRealPart = -b / (2 * a);
      const realPart = Object.is(rawRealPart, -0) ? 0 : rawRealPart;
      const imaginaryPart = Math.sqrt(-discriminant) / (2 * Math.abs(a));

      if (!Number.isFinite(realPart) || !Number.isFinite(imaginaryPart)) {
        throw new Error("Equation solution exceeds the supported numeric range.");
      }

      return {
        type: "quadratic",
        discriminant,
        nature: "two_complex_roots",
        realPart,
        imaginaryPart,
        roots: [
          { real: realPart, imaginary: imaginaryPart },
          { real: realPart, imaginary: -imaginaryPart }
        ]
      };
    }

    const squareRoot = Math.sqrt(discriminant);
    const q = -0.5 * (b + (b < 0 ? -squareRoot : squareRoot));

    let roots;

    if (discriminant === 0) {
      roots = [-b / (2 * a)];
    } else if (q === 0) {
      roots = [
        (-b + squareRoot) / (2 * a),
        (-b - squareRoot) / (2 * a)
      ];
    } else {
      roots = [q / a, c / q].sort((x, y) => x - y);
    }

    if (!roots.every(Number.isFinite)) {
      throw new Error("Equation solution exceeds the supported numeric range.");
    }

    return {
      type: "quadratic",
      discriminant,
      nature: discriminant === 0 ? "one_repeated_real_root" : "two_distinct_real_roots",
      roots
    };
  };
}
