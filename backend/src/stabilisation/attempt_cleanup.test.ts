import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import {
  mkdtemp,
  mkdir,
  writeFile,
  utimes,
  readFile,
  rm,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { removeAbandonedAttempts } from "./attempt_cleanup.js";

test("startup removes expired attempt files but keeps fresh attempts and completed previews", async () => {
  const root = await mkdtemp(join(tmpdir(), "stabilisation-cleanup-"));
  try {
    const directory = join(
      root,
      "stabilised",
      randomUUID(),
      randomUUID(),
      "sift_similarity",
      "1",
      "1",
    );
    await mkdir(directory, { recursive: true });
    const old = join(directory, `${randomUUID()}.png.part`);
    const fresh = join(directory, `${randomUUID()}.png.part`);
    const completed = join(directory, `${randomUUID()}.png`);
    await Promise.all([
      writeFile(old, "old"),
      writeFile(fresh, "fresh"),
      writeFile(completed, "keep"),
    ]);
    const now = new Date();
    await utimes(
      old,
      new Date(now.getTime() - 11 * 60_000),
      new Date(now.getTime() - 11 * 60_000),
    );
    assert.equal(await removeAbandonedAttempts(root, now), 1);
    await assert.rejects(readFile(old), { code: "ENOENT" });
    assert.equal((await readFile(fresh)).toString(), "fresh");
    assert.equal((await readFile(completed)).toString(), "keep");
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
