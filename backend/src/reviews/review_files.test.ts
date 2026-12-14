import assert from "node:assert/strict";
import { mkdtemp, mkdir, chmod, stat, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { ReviewFiles } from "./review_files.js";

test("fresh review staging grants write access to the worker group", async () => {
  const root = await mkdtemp(join(tmpdir(), "review-fresh-permissions-"));
  const files = new ReviewFiles(root);
  try {
    await files.initialize();
    assert.equal((await stat(files.directoryPath())).mode & 0o777, 0o770);
    assert.ok((await stat(join(root, "staging"))).mode & 0o010);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("review staging becomes writable by the processing worker group", async () => {
  const root = await mkdtemp(join(tmpdir(), "review-permissions-"));
  const files = new ReviewFiles(root);
  try {
    await mkdir(files.directoryPath(), { recursive: true });
    await chmod(files.directoryPath(), 0o750);
    await files.initialize();
    assert.equal((await stat(files.directoryPath())).mode & 0o777, 0o770);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
