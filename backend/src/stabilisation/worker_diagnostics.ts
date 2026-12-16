export function workerErrorDetails(error: unknown): Record<string, unknown> {
  if (!(error instanceof Error)) return { type: typeof error };
  const processError = error as Error & {
    code?: unknown;
    signal?: unknown;
    killed?: unknown;
  };
  return {
    name: error.name,
    ...(typeof processError.code === "string" ||
    typeof processError.code === "number"
      ? { code: processError.code }
      : {}),
    ...(typeof processError.signal === "string"
      ? { signal: processError.signal }
      : {}),
    ...(typeof processError.killed === "boolean"
      ? { killed: processError.killed }
      : {}),
  };
}
