import assert from "node:assert/strict";
import { test } from "node:test";
import { closeServer } from "../server_shutdown.js";

test("shutdown closes the database pool after app closure fails", async () => {
  const appFailure = new Error("app close failed");
  let poolWasClosed = false;
  await assert.rejects(
    closeServer(
      { close: async () => Promise.reject(appFailure) },
      {
        end: async () => {
          poolWasClosed = true;
        },
      },
    ),
    (error: unknown) => error === appFailure,
  );
  assert.equal(poolWasClosed, true);
});
