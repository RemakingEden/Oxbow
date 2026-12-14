export type ProcessorResult =
  | { status: "rejected"; code: string }
  | {
      status: "succeeded";
      coverage: number;
      diagnostics: Record<string, unknown> & { matrix: number[][] };
    };

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function isFiniteJson(value: unknown, depth = 0): boolean {
  if (depth > 4) return false;
  if (value === null || typeof value === "string" || typeof value === "boolean")
    return true;
  if (typeof value === "number") return Number.isFinite(value);
  if (Array.isArray(value))
    return (
      value.length <= 32 && value.every((item) => isFiniteJson(item, depth + 1))
    );
  if (isRecord(value))
    return (
      Object.keys(value).length <= 32 &&
      Object.values(value).every((item) => isFiniteJson(item, depth + 1))
    );
  return false;
}

function isTransformMatrix(value: unknown): value is number[][] {
  return (
    Array.isArray(value) &&
    value.length === 3 &&
    value.every(
      (row) =>
        Array.isArray(row) &&
        row.length === 3 &&
        row.every(
          (entry) => typeof entry === "number" && Number.isFinite(entry),
        ),
    )
  );
}

function hasValidDiagnostics(
  value: unknown,
): value is Record<string, unknown> & { matrix: number[][] } {
  return (
    isRecord(value) &&
    isFiniteJson(value) &&
    JSON.stringify(value).length <= 8192 &&
    isTransformMatrix(value.matrix)
  );
}

export function parseProcessorResult(value: unknown): ProcessorResult {
  if (!isRecord(value)) throw new Error("Invalid processor result");
  if (value.status === "rejected") {
    if (typeof value.code !== "string" || !/^[a-z_]{1,64}$/.test(value.code))
      throw new Error("Invalid processor rejection");
    return { status: "rejected", code: value.code };
  }
  if (value.status !== "succeeded") throw new Error("Invalid processor result");
  const diagnostics = value.diagnostics;
  if (
    typeof value.coverage !== "number" ||
    !Number.isFinite(value.coverage) ||
    value.coverage < 0 ||
    value.coverage > 1 ||
    !hasValidDiagnostics(diagnostics)
  ) {
    throw new Error("Invalid processor success");
  }
  return {
    status: "succeeded",
    coverage: value.coverage,
    diagnostics,
  };
}
