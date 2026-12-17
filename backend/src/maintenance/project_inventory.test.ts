import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import type { Pool, PoolClient } from "pg";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { PhotoFiles } from "../spots/photo_files.js";
import { SpotStorage } from "../spots/spot_storage.js";
import { readProjectInventory } from "./project_inventory.js";

test("inventory preserves its read failure and discards a client when rollback fails", async () => {
  const original = new Error("inventory read failed");
  let releasedWith: Error | boolean | undefined;
  const client = {
    async query(sql: string) {
      if (sql === "SHOW server_version_num") throw original;
      if (sql === "ROLLBACK") throw new Error("connection lost");
      return { rows: [] };
    },
    release(reason?: Error | boolean) {
      releasedWith = reason;
    },
  } as unknown as PoolClient;
  const pool = { connect: async () => client } as unknown as Pool;

  await assert.rejects(
    readProjectInventory(pool),
    (error: unknown) => error === original,
  );
  assert.equal(releasedWith, true);
});

test("inventory digest changes when only a report timestamp changes by one microsecond", async () => {
  const project = await fixture();
  try {
    const photo = manifest();
    const storage = new SpotStorage(project.pool, new PhotoFiles(project.root));
    await storage.save(randomUUID(), photo, bytes);
    await project.pool.query(
      "INSERT INTO photo_reports(observation_id, reason, created_at) VALUES ($1, 'Other', '2026-01-01T00:00:00.000001Z')",
      [photo.observationId],
    );
    const before = await readProjectInventory(project.pool);
    await project.pool.query(
      "UPDATE photo_reports SET created_at = created_at + interval '1 microsecond'",
    );
    const after = await readProjectInventory(project.pool);
    assert.notEqual(after.digest, before.digest);
    assert.equal(
      (await readProjectInventory(project.pool)).digest,
      after.digest,
    );
  } finally {
    await project.close();
  }
});
