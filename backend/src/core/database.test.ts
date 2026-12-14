import assert from "node:assert/strict";
import { test } from "node:test";
import type { Pool, PoolClient } from "pg";
import { migrate } from "../database.js";

test("migration preserves the query failure and discards a client when rollback fails", async () => {
  const original = new Error("schema write failed");
  let releasedWith: Error | boolean | undefined;
  const client = {
    async query(sql: string) {
      if (sql.startsWith("CREATE TABLE")) throw original;
      if (sql === "ROLLBACK") throw new Error("connection lost");
      return { rows: [{ locked: true }] };
    },
    release(reason?: Error | boolean) {
      releasedWith = reason;
    },
  } as unknown as PoolClient;
  const pool = { connect: async () => client } as unknown as Pool;

  await assert.rejects(migrate(pool), (error: unknown) => error === original);
  assert.equal(releasedWith, true);
});
