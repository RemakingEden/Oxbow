import assert from "node:assert/strict";
import { test } from "node:test";
import { parseProcessorResult } from "./processor_result.js";

test("processor success requires bounded coverage and a finite transform", () => {
  const success = {
    status: "succeeded",
    coverage: 0.91,
    diagnostics: {
      matches: 42,
      matrix: [
        [1, 0, 4],
        [0, 1, -3],
        [0, 0, 1],
      ],
    },
  };
  assert.deepEqual(parseProcessorResult(success), success);
  for (const result of [
    { ...success, coverage: 1.1 },
    { ...success, diagnostics: { matrix: [[Infinity]] } },
    {
      ...success,
      diagnostics: {
        matrix: [
          [1, 0, 0],
          [0, 1, 0],
        ],
      },
    },
    {
      ...success,
      diagnostics: {
        matrix: [
          [1, 0, 0],
          [0, 1, 0],
          [0, 0, NaN],
        ],
      },
    },
    { ...success, diagnostics: { matrix: "invalid" } },
  ]) {
    assert.throws(() => parseProcessorResult(result));
  }
});

test("processor rejection accepts a bounded safe code only", () => {
  assert.deepEqual(
    parseProcessorResult({ status: "rejected", code: "insufficient_matches" }),
    { status: "rejected", code: "insufficient_matches" },
  );
  for (const result of [
    { status: "rejected", code: "../secret" },
    { status: "unknown" },
    null,
  ]) {
    assert.throws(() => parseProcessorResult(result));
  }
});
