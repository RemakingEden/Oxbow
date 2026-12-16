import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import Fastify from "fastify";
import pg from "pg";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { migrate } from "../database.js";
import { requireAdministrator, requireSpotCreation } from "./access.js";

const secret = "a".repeat(64);
const nextSecret = "b".repeat(64);
const renderSecret = Buffer.alloc(32, 7).toString("base64");
const pool = new pg.Pool({
  connectionString:
    process.env.TEST_DATABASE_URL ??
    "postgres://postgres:rewilding_test@127.0.0.1:55439/rewilding_test",
});
const config = readConfig({
  DATABASE_URL: "postgres://localhost/test",
  ADMIN_SECRET: secret,
});
let id: string;
before(async () => {
  await migrate(pool);
  id = (await pool.query<{ id: string }>("SELECT id FROM installation"))
    .rows[0]!.id;
});
after(async () => {
  await pool.end();
});

for (const policy of [false, true]) {
  test(`access reflects visitor policy ${policy} and validates supplied credentials`, async () => {
    const app = await createApp(pool, {
      ...config,
      allowVisitorSpotCreation: policy,
    });
    const headers = { "x-rewilding-installation": id };
    const visitor = await app.inject({ url: "/api/v1/access", headers });
    assert.equal(visitor.statusCode, 200);
    assert.deepEqual(visitor.json(), {
      installationId: id,
      isAdministrator: false,
      canCreateSpots: policy,
    });
    const admin = await app.inject({
      url: "/api/v1/access",
      headers: { ...headers, authorization: `bEaReR ${secret}` },
    });
    assert.equal(admin.statusCode, 200);
    assert.deepEqual(admin.json(), {
      installationId: id,
      isAdministrator: true,
      canCreateSpots: true,
    });
    for (const authorization of [
      "invalid",
      `Bearer ${nextSecret}`,
      "Bearer",
      `Basic ${secret}`,
    ]) {
      const response = await app.inject({
        url: "/api/v1/access",
        headers: { ...headers, authorization },
      });
      assert.equal(response.statusCode, 401);
      assert.ok(!response.body.includes(secret));
      assert.ok(!response.body.includes(nextSecret));
    }
    assert.equal((await app.inject("/api/v1/access")).statusCode, 400);
    assert.equal(
      (
        await app.inject({
          url: "/api/v1/access",
          headers: {
            "x-rewilding-installation": "other",
            authorization: `Bearer ${secret}`,
          },
        })
      ).statusCode,
      409,
    );
    await app.close();
  });
  test(`direct protected requests enforce policy ${policy}`, async () => {
    const app = Fastify();
    const options = { ...config, allowVisitorSpotCreation: policy };
    app.post(
      "/administrator",
      { preHandler: requireAdministrator(pool, options) },
      async () => ({ ok: true }),
    );
    app.post(
      "/spot",
      { preHandler: requireSpotCreation(pool, options) },
      async () => ({ ok: true }),
    );
    const headers = { "x-rewilding-installation": id };
    assert.equal(
      (await app.inject({ method: "POST", url: "/administrator", headers }))
        .statusCode,
      403,
    );
    assert.equal(
      (await app.inject({ method: "POST", url: "/spot", headers })).statusCode,
      policy ? 200 : 403,
    );
    for (const url of ["/administrator", "/spot"]) {
      assert.equal(
        (
          await app.inject({
            method: "POST",
            url,
            headers: { ...headers, authorization: `Bearer ${nextSecret}` },
          })
        ).statusCode,
        401,
      );
      assert.equal(
        (
          await app.inject({
            method: "POST",
            url,
            headers: { ...headers, authorization: `Bearer ${secret}` },
          })
        ).statusCode,
        200,
      );
    }
    await app.close();
  });
}

test("Render-generated administrator secret authenticates", async () => {
  const app = await createApp(pool, { ...config, adminSecret: renderSecret });
  const response = await app.inject({
    url: "/api/v1/access",
    headers: {
      "x-rewilding-installation": id,
      authorization: `Bearer ${renderSecret}`,
    },
  });
  assert.equal(response.statusCode, 200);
  assert.equal(response.json().isAdministrator, true);
  await app.close();
});
test("administrator passphrase authenticates without appearing in the response", async () => {
  const passphrase = "planet meadow copper velvet harbor willow";
  const app = await createApp(pool, { ...config, adminSecret: passphrase });
  const response = await app.inject({
    url: "/api/v1/access",
    headers: {
      "x-rewilding-installation": id,
      authorization: `Bearer ${passphrase}`,
    },
  });
  assert.equal(response.statusCode, 200);
  assert.equal(response.json().isAdministrator, true);
  assert.equal(response.body.includes(passphrase), false);
  await app.close();
});
test("encoded administrator password supports spaces, symbols, and Unicode", async () => {
  const password = "Words with SPACES! café 🔑";
  const app = await createApp(pool, { ...config, adminSecret: password });
  const encoded = Buffer.from(password, "utf8").toString("base64url");
  const response = await app.inject({
    url: "/api/v1/access",
    headers: {
      "x-rewilding-installation": id,
      authorization: `Oxbow ${encoded}`,
    },
  });
  assert.equal(response.statusCode, 200);
  assert.equal(response.json().isAdministrator, true);
  assert.ok(!response.body.includes(password));
  assert.equal(
    (
      await app.inject({
        url: "/api/v1/access",
        headers: {
          "x-rewilding-installation": id,
          authorization: `Oxbow ${Buffer.from("wrong").toString("base64url")}`,
        },
      })
    ).statusCode,
    401,
  );
  await app.close();
});
test("rotation invalidates old credentials without changing the installation", async () => {
  const app = await createApp(pool, { ...config, adminSecret: nextSecret });
  const headers = { "x-rewilding-installation": id };
  assert.equal(
    (
      await app.inject({
        url: "/api/v1/access",
        headers: { ...headers, authorization: `Bearer ${secret}` },
      })
    ).statusCode,
    401,
  );
  const response = await app.inject({
    url: "/api/v1/access",
    headers: { ...headers, authorization: `Bearer ${nextSecret}` },
  });
  assert.equal(response.statusCode, 200);
  assert.equal(response.json().installationId, id);
  await app.close();
});
test("database outage fails closed without disclosing credentials", async () => {
  const broken = new pg.Pool({
    connectionString: "postgres://unused@127.0.0.1:1/test",
    connectionTimeoutMillis: 100,
  });
  const app = await createApp(broken, config);
  const response = await app.inject({
    url: "/api/v1/access",
    headers: {
      "x-rewilding-installation": id,
      authorization: `Bearer ${secret}`,
    },
  });
  assert.equal(response.statusCode, 503);
  assert.ok(!response.body.includes(secret));
  await app.close();
  await broken.end();
});
test("startup rejects a missing or short administrator password", () => {
  for (const value of [undefined, "", "short", "1234567"]) {
    assert.throws(() =>
      readConfig({
        DATABASE_URL: "postgres://localhost/test",
        ...(value === undefined ? {} : { ADMIN_SECRET: value }),
      }),
    );
  }
});
