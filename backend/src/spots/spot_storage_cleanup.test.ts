import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { mock, test } from "node:test";
import type { Pool, PoolClient } from "pg";
import { bytes, manifest } from "../../test/spot_fixture.js";
import { PhotoFiles } from "./photo_files.js";
import { SpotStorage } from "./spot_storage.js";

test("failed upload rollback keeps the original error and discards the locked client", async () => {
  const root = await mkdtemp(join(tmpdir(), "rewilding-rollback-"));
  const original = new Error("insert failed");
  let releasedWith: Error | boolean | undefined;
  const client = {
    async query(sql: string) {
      if (sql.startsWith("SELECT pg_try_advisory_lock"))
        return { rows: [{ locked: true }] };
      if (sql.startsWith("SELECT * FROM")) return { rows: [] };
      if (sql.startsWith("INSERT INTO spot_baselines")) throw original;
      if (sql === "ROLLBACK") throw new Error("rollback failed");
      return { rows: [] };
    },
    release(reason?: Error | boolean) {
      releasedWith = reason;
    },
  } as unknown as PoolClient;
  const pool = { connect: async () => client } as unknown as Pool;
  const log = mock.method(console, "error", () => {});
  try {
    const storage = new SpotStorage(pool, new PhotoFiles(root));
    await assert.rejects(
      storage.save(randomUUID(), manifest(), bytes),
      (error: unknown) => error === original,
    );
    assert.equal(releasedWith, true);
    assert.match(String(log.mock.calls[0]?.arguments[0]), /rollback failed/i);
  } finally {
    log.mock.restore();
    await rm(root, { recursive: true, force: true });
  }
});

test("failed advisory unlock discards the client and reports the cleanup failure", async () => {
  const original = new Error("lookup failed");
  let releasedWith: Error | boolean | undefined;
  const client = {
    async query(sql: string) {
      if (sql.startsWith("SELECT pg_try_advisory_lock"))
        return { rows: [{ locked: true }] };
      if (sql.startsWith("SELECT * FROM spot_baselines")) throw original;
      if (sql === "SELECT pg_advisory_unlock_all()")
        throw new Error("unlock failed");
      return { rows: [] };
    },
    release(reason?: Error | boolean) {
      releasedWith = reason;
    },
  } as unknown as PoolClient;
  const pool = { connect: async () => client } as unknown as Pool;
  const log = mock.method(console, "error", () => {});
  try {
    const storage = new SpotStorage(pool, new PhotoFiles("/unused"));
    await assert.rejects(
      storage.save(randomUUID(), manifest(), bytes),
      (error: unknown) => error === original,
    );
    assert.equal(releasedWith, true);
    assert.match(String(log.mock.calls[0]?.arguments[0]), /unlock failed/i);
  } finally {
    log.mock.restore();
  }
});
