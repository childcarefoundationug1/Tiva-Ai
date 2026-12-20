const MAX_VALUES = 1000;

export function createStatisticsTool() {
  return async input => {
    if (!input || typeof input !== "object" || Array.isArray(input)) {
      throw new Error("Statistics requires an object containing a values array.");
    }

    const values = input.values;

    if (
      !Array.isArray(values) ||
      values.length === 0 ||
      values.length > MAX_VALUES ||
      !values.every(value => typeof value === "number" && Number.isFinite(value))
    ) {
      throw new Error("Provide between 1 and 1000 finite numeric values.");
    }

    const sorted = [...values].sort((a, b) => a - b);
    const count = values.length;
    const sum = values.reduce((total, value) => total + value, 0);

    if (!Number.isFinite(sum)) {
      throw new Error("Statistics calculation exceeded the supported numeric range.");
    }

    const mean = sum / count;
    const middle = Math.floor(count / 2);
    const median = count % 2 === 0
      ? sorted[middle - 1] / 2 + sorted[middle] / 2
      : sorted[middle];

    const frequencies = new Map();
    for (const value of values) {
      frequencies.set(value, (frequencies.get(value) || 0) + 1);
    }

    const highestFrequency = Math.max(...frequencies.values());
    const modes = highestFrequency > 1
      ? [...frequencies.entries()]
          .filter(([, frequency]) => frequency === highestFrequency)
          .map(([value]) => value)
          .sort((a, b) => a - b)
      : [];

    const squaredDifferences = values.map(value => (value - mean) ** 2);
    const squaredTotal = squaredDifferences.reduce((total, value) => total + value, 0);
    const populationVariance = squaredTotal / count;
    const sampleVariance = count > 1 ? squaredTotal / (count - 1) : null;

    const result = {
      count,
      sum,
      mean,
      median,
      modes,
      minimum: sorted[0],
      maximum: sorted[count - 1],
      range: sorted[count - 1] - sorted[0],
      populationVariance,
      populationStandardDeviation: Math.sqrt(populationVariance),
      sampleVariance,
      sampleStandardDeviation: sampleVariance === null
        ? null
        : Math.sqrt(sampleVariance)
    };

    for (const [key, value] of Object.entries(result)) {
      if (typeof value === "number" && !Number.isFinite(value)) {
        throw new Error(`Statistics calculation produced an invalid ${key}.`);
      }
    }

    return result;
  };
}
