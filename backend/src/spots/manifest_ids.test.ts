import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import test from "node:test";
import { validId } from "./manifest.js";

test("externally supplied IDs are lowercase UUIDv4", () => {
  const generated = randomUUID();
  assert.equal(validId(generated), true);
  assert.equal(validId("123e4567-e89b-12d3-a456-426614174000"), false);
  assert.equal(validId("123e4567-e89b-42d3-7456-426614174000"), false);
  assert.equal(validId(generated.toUpperCase()), false);
  assert.equal(validId("../originals/example.jpg"), false);
});
