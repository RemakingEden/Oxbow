import assert from "node:assert/strict";
import { test } from "node:test";
import type { Pool, PoolClient } from "pg";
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
