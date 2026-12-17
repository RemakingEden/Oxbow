import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import test from "node:test";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { PhotoFlagged, type PhotoModeration } from "./photo_moderation.js";

function multipart(metadata: unknown) {
  const boundary = "moderation-test";
  return {
    headers: { "content-type": `multipart/form-data; boundary=${boundary}` },
    payload: Buffer.concat([
      Buffer.from(
        `--${boundary}\r\nContent-Disposition: form-data; name="metadata"\r\n\r\n${JSON.stringify(metadata)}\r\n--${boundary}\r\nContent-Disposition: form-data; name="image"; filename="photo.jpg"\r\nContent-Type: image/jpeg\r\n\r\n`,
      ),
      bytes,
      Buffer.from(`\r\n--${boundary}--\r\n`),
    ]),
  };
}

test("flagged visitor photos are neither staged nor published; admins bypass moderation", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
  });
  let checks = 0;
  const moderation: PhotoModeration = {
    async check() {
      checks++;
      throw new PhotoFlagged();
    },
  };
  const app = await createApp(
    f.pool,
    settings,
    undefined,
    undefined,
    undefined,
    moderation,
  );
  const visitor = {
    "x-rewilding-installation": f.id,
    "x-oxbow-contributor": randomUUID(),
  };
  const admin = { ...visitor, authorization: `Bearer ${"a".repeat(64)}` };
  try {
    const spotId = randomUUID();
    const direct = multipart(manifest());
    const rejected = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${spotId}`,
      ...direct,
      headers: { ...direct.headers, ...visitor },
    });
    assert.equal(rejected.statusCode, 422, rejected.body);
    assert.equal(rejected.json().code, "photo_flagged");
    assert.equal(
      (await f.pool.query("SELECT 1 FROM observations")).rowCount,
      0,
    );

    const reviewId = randomUUID();
    const review = multipart({
      captureId: randomUUID(),
      spotId: randomUUID(),
      image: {
        checksum: createHash("sha256").update(bytes).digest("hex"),
        length: bytes.length,
        mediaType: "image/jpeg",
      },
    });
    const staged = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${reviewId}`,
      ...review,
      headers: { ...review.headers, ...visitor },
    });
    assert.equal(staged.statusCode, 422, staged.body);
    assert.equal(
      (
        await f.pool.query("SELECT 1 FROM review_stages WHERE review_id=$1", [
          reviewId,
        ])
      ).rowCount,
      0,
    );

    const accepted = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${spotId}`,
      ...direct,
      headers: { ...direct.headers, ...admin },
    });
    assert.equal(accepted.statusCode, 200, accepted.body);
    assert.equal(checks, 2);
  } finally {
    await app.close();
    await f.close();
  }
});

test("a visitor cannot promote an administrator-staged photo without moderation", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
  });
  const moderation: PhotoModeration = {
    async check() {
      throw new PhotoFlagged();
    },
  };
  const app = await createApp(
    f.pool,
    settings,
    undefined,
    undefined,
    undefined,
    moderation,
  );
  const visitor = {
    "x-rewilding-installation": f.id,
    "x-oxbow-contributor": randomUUID(),
  };
  const admin = { ...visitor, authorization: `Bearer ${"a".repeat(64)}` };
  const capture = manifest();
  const spotId = randomUUID();
  const reviewId = randomUUID();
  const review = multipart({
    captureId: capture.observationId,
    spotId,
    image: capture.image,
  });
  try {
    const staged = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${reviewId}`,
      ...review,
      headers: { ...review.headers, ...admin },
    });
    assert.equal(staged.statusCode, 200, staged.body);
    const confirm = await app.inject({
      method: "POST",
      url: `/api/v1/staged-photos/${reviewId}/confirm`,
      headers: visitor,
      payload: { spotId, metadata: capture },
    });
    assert.equal(confirm.statusCode, 422, confirm.body);
    assert.equal(confirm.json().code, "photo_flagged");
    assert.equal(
      (
        await f.pool.query(
          "SELECT state FROM review_stages WHERE review_id=$1",
          [reviewId],
        )
      ).rows[0]?.state,
      "canceled",
    );
    assert.equal(
      (await f.pool.query("SELECT 1 FROM observations")).rowCount,
      0,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("project reports, administrator actions and contributor blocks", async () => {
  const f = await fixture();
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      PHOTO_DIRECTORY: f.root,
      ALLOW_VISITOR_SPOT_CREATION: "true",
    }),
  );
  const visitor = {
    "x-rewilding-installation": f.id,
    "x-oxbow-contributor": randomUUID(),
  };
  const admin = { ...visitor, authorization: `Bearer ${"a".repeat(64)}` };
  const token = randomUUID();
  const upload = async (
    metadata: ReturnType<typeof manifest>,
    spot: string,
  ) => {
    const data = multipart(metadata);
    return app.inject({
      method: "PUT",
      url: `/api/v1/spots/${spot}`,
      payload: data.payload,
      headers: { ...visitor, ...data.headers, "x-oxbow-contributor": token },
    });
  };
  try {
    const photo = manifest(),
      spot = randomUUID();
    const staged = multipart({
      captureId: photo.observationId,
      spotId: spot,
      image: photo.image,
    });
    const missing = { "x-rewilding-installation": f.id };
    for (const url of [
      `/api/v1/spots/${spot}`,
      `/api/v1/spots/${spot}/observations/${photo.observationId}`,
      `/api/v1/staged-photos/${randomUUID()}`,
    ]) {
      const denied = await app.inject({
        method: "PUT",
        url,
        headers: { ...missing, ...staged.headers },
        payload: staged.payload,
      });
      assert.equal(denied.statusCode, 400, denied.body);
      assert.equal(denied.json().code, "invalid_contributor_token");
    }
    const confirmation = await app.inject({
      method: "POST",
      url: `/api/v1/staged-photos/${randomUUID()}/confirm`,
      headers: missing,
      payload: { spotId: spot, metadata: photo },
    });
    assert.equal(confirmation.json().code, "invalid_contributor_token");
    const invalid = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${randomUUID()}`,
      headers: {
        ...visitor,
        ...staged.headers,
        "x-oxbow-contributor": "b".repeat(63),
      },
      payload: staged.payload,
    });
    assert.equal(invalid.statusCode, 400);
    assert.equal(invalid.json().code, "invalid_contributor_token");
    const saved = await upload(photo, spot);
    assert.equal(saved.statusCode, 200, saved.body);
    const history = await app.inject({
      url: `/api/v1/spots/${spot}/observations`,
      headers: visitor,
    });
    assert.equal(
      history.json().observations[0].contributorId,
      createHash("sha256").update(token).digest("hex"),
    );
    const url = "/api/v1/admin/reports";
    const target = url + "/" + photo.observationId;
    for (const headers of [visitor, admin]) {
      const result = await app.inject({ url, headers });
      assert.equal(result.statusCode, headers === visitor ? 403 : 200);
    }
    for (const headers of [
      missing,
      { ...missing, "x-oxbow-contributor": "b".repeat(64) },
      {
        ...missing,
        "x-oxbow-contributor": "11111111-1111-5111-8111-111111111111",
      },
    ]) {
      const denied = await app.inject({
        method: "POST",
        url: `/api/v1/observations/${photo.observationId}/reports`,
        headers,
        payload: { reason: "Other" },
      });
      assert.equal(denied.statusCode, 400);
      assert.equal(denied.json().code, "invalid_contributor_token");
    }
    const own = await app.inject({
      method: "POST",
      url: `/api/v1/observations/${photo.observationId}/reports`,
      headers: { ...visitor, "x-oxbow-contributor": token },
      payload: { reason: "Other" },
    });
    assert.equal(own.statusCode, 403);
    assert.equal(own.json().code, "own_photo");
    assert.deepEqual((await app.inject({ url, headers: admin })).json(), []);
    for (const reason of [
      "Privacy concern",
      "Privacy concern",
      "Contributor abuse",
    ]) {
      const response = await app.inject({
        method: "POST",
        url: `/api/v1/observations/${photo.observationId}/reports`,
        headers: visitor,
        payload: { reason },
      });
      assert.equal(response.statusCode, 204, response.body);
    }
    const queue = async () =>
      (await app.inject({ url, headers: admin })).json();
    assert.deepEqual(await queue(), [
      {
        id: photo.observationId,
        spot,
        kind: "baseline",
        reasons: ["Contributor abuse", "Privacy concern"],
        blockable: true,
      },
    ]);
    for (const headers of [visitor, admin]) {
      assert.equal(
        (await app.inject({ method: "POST", url: target + "/block", headers }))
          .statusCode,
        headers === visitor ? 403 : 204,
      );
    }
    const blocked = await upload(manifest(), randomUUID());
    assert.equal(blocked.statusCode, 403);
    assert.equal(blocked.json().code, "contributor_blocked");
    const repeatBlock = await app.inject({
      method: "POST",
      url: target + "/block",
      headers: admin,
    });
    assert.equal(repeatBlock.statusCode, 409);
    assert.equal(repeatBlock.json().code, "contributor_not_blockable");
    assert.deepEqual(
      (await queue()).map((entry: { blockable: boolean }) => entry.blockable),
      [false],
    );
    assert.equal(
      (await app.inject({ method: "DELETE", url: target, headers: admin }))
        .statusCode,
      204,
    );
    assert.deepEqual(await queue(), []);

    const blocks = "/api/v1/admin/blocked-contributors";
    const contributorId = createHash("sha256").update(token).digest("hex");
    const list = async () =>
      (await app.inject({ url: blocks, headers: admin })).json();
    assert.deepEqual(await list(), {
      contributors: [contributorId],
      nextCursor: null,
    });
    const unblock = () =>
      app.inject({
        method: "DELETE",
        url: blocks + "/" + contributorId,
        headers: admin,
      });
    assert.equal((await unblock()).statusCode, 204);
    assert.equal((await unblock()).statusCode, 204);
    assert.deepEqual(await list(), { contributors: [], nextCursor: null });
    const accepted = await upload(manifest(), randomUUID());
    assert.equal(accepted.statusCode, 200, accepted.body);

    const reportPrivacy = () =>
      app.inject({
        method: "POST",
        url: `/api/v1/observations/${photo.observationId}/reports`,
        headers: visitor,
        payload: { reason: "Privacy concern" },
      });
    assert.equal((await reportPrivacy()).statusCode, 204);
    await f.pool.query(
      `UPDATE spot_baselines SET removal_state='marked', recycled_at=now(),
         purge_after=now()+interval '1 day' WHERE spot_id=$1`,
      [spot],
    );
    const removed = await reportPrivacy();
    assert.equal(removed.statusCode, 404);
    assert.equal(removed.json().code, "photo_not_found");
  } finally {
    await app.close();
    await f.close();
  }
});

test("reports reject malformed bodies and unknown fields before looking up the photo", async () => {
  const project = await fixture();
  const app = await createApp(
    project.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      PHOTO_DIRECTORY: project.root,
    }),
  );
  const headers = {
    "x-rewilding-installation": project.id,
    "x-oxbow-contributor": randomUUID(),
    "content-type": "application/json",
  };
  const url = `/api/v1/observations/${randomUUID()}/reports`;
  try {
    for (const body of [
      { reason: "Other", extra: true },
      null,
      [],
      "Other",
      {},
      { reason: 1 },
      { reason: "Unknown" },
    ]) {
      const response = await app.inject({
        method: "POST",
        url,
        headers,
        payload: JSON.stringify(body),
      });
      assert.equal(response.statusCode, 400, response.body);
      assert.equal(response.json().code, "invalid_report");
    }
    const missing = await app.inject({
      method: "POST",
      url,
      headers,
      payload: { reason: "Other" },
    });
    assert.equal(missing.statusCode, 404);
    assert.equal(missing.json().code, "photo_not_found");
    await project.pool.query(
      "ALTER TABLE photo_reports RENAME TO unavailable_reports",
    );
    const unavailable = await app.inject({
      method: "POST",
      url,
      headers,
      payload: { reason: "Other" },
    });
    assert.equal(unavailable.statusCode, 503);
    assert.doesNotMatch(unavailable.body, /photo_reports/);
  } finally {
    await app.close();
    await project.close();
  }
});

test("only verified administrators can list or remove contributor blocks", async () => {
  const f = await fixture();
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      PHOTO_DIRECTORY: f.root,
    }),
  );
  const url = "/api/v1/admin/blocked-contributors";
  const visitor = {
    "x-rewilding-installation": f.id,
    "x-oxbow-contributor": randomUUID(),
  };
  const admin = { ...visitor, authorization: `Bearer ${"a".repeat(64)}` };
  const id = "e".repeat(64);
  try {
    for (const request of [
      { method: "GET", url },
      { method: "DELETE", url: url + "/" + id },
    ]) {
      for (const [headers, status] of [
        [visitor, 403],
        [{ ...visitor, authorization: `Bearer ${"b".repeat(64)}` }, 401],
        [{ ...admin, "x-rewilding-installation": randomUUID() }, 409],
        [{ authorization: admin.authorization }, 400],
      ] as const) {
        const response = await app.inject({ ...request, headers });
        assert.equal(response.statusCode, status, response.body);
      }
    }
    for (const invalid of [id.toUpperCase(), id.slice(1), "g".repeat(64)]) {
      assert.equal(
        (await app.inject({ url: url + "?after=" + invalid, headers: admin }))
          .statusCode,
        400,
      );
      assert.equal(
        (
          await app.inject({
            method: "DELETE",
            url: url + "/" + invalid,
            headers: admin,
          })
        ).statusCode,
        400,
      );
    }
    assert.equal(
      (
        await app.inject({
          url: url + "?after=" + id + "&after=" + id,
          headers: admin,
        })
      ).statusCode,
      400,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("blocked contributors page by ascending ID even when the cursor is unblocked", async () => {
  const f = await fixture();
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      PHOTO_DIRECTORY: f.root,
    }),
  );
  const url = "/api/v1/admin/blocked-contributors";
  const headers = {
    "x-rewilding-installation": f.id,
    authorization: `Bearer ${"a".repeat(64)}`,
  };
  const ids = Array.from({ length: 51 }, (_, i) =>
    i.toString(16).padStart(64, "0"),
  );
  try {
    await f.pool.query(
      "INSERT INTO blocked_contributors(id) SELECT unnest($1::text[])",
      [[...ids].reverse()],
    );
    assert.deepEqual((await app.inject({ url, headers })).json(), {
      contributors: ids.slice(0, 50),
      nextCursor: ids[49],
    });
    const next = async () =>
      (await app.inject({ url: url + "?after=" + ids[49], headers })).json();
    const lastPage = { contributors: ids.slice(50), nextCursor: null };
    assert.deepEqual(await next(), lastPage);
    assert.equal(
      (
        await app.inject({
          method: "DELETE",
          url: url + "/" + ids[49],
          headers,
        })
      ).statusCode,
      204,
    );
    assert.deepEqual(await next(), lastPage);
    assert.deepEqual((await app.inject({ url, headers })).json(), {
      contributors: ids.filter((_, i) => i !== 49),
      nextCursor: null,
    });
  } finally {
    await app.close();
    await f.close();
  }
});

for (const kind of ["new spot", "repeat"]) {
  test(`${kind} preflight checks the contributor before capture and reflects unblocking`, async () => {
    const f = await fixture();
    const app = await createApp(
      f.pool,
      readConfig({
        DATABASE_URL: "postgres://localhost/test",
        ADMIN_SECRET: "a".repeat(64),
        PHOTO_DIRECTORY: f.root,
        ALLOW_VISITOR_SPOT_CREATION: "true",
      }),
    );
    const visitor = {
      "x-rewilding-installation": f.id,
      "x-oxbow-contributor": randomUUID(),
    };
    const spot = randomUUID();
    const url =
      kind === "new spot"
        ? "/api/v1/access"
        : `/api/v1/spots/${spot}/capture-availability`;
    const token = randomUUID();
    const id = createHash("sha256").update(token).digest("hex");
    const headers = { ...visitor, "x-oxbow-contributor": token };
    try {
      const data = multipart(manifest());
      const saved = await app.inject({
        method: "PUT",
        url: `/api/v1/spots/${spot}`,
        payload: data.payload,
        headers: { ...visitor, ...data.headers },
      });
      assert.equal(saved.statusCode, 200, saved.body);
      await f.pool.query("INSERT INTO blocked_contributors(id) VALUES ($1)", [
        id,
      ]);
      const blocked = await app.inject({ url, headers });
      assert.equal(blocked.statusCode, 403, blocked.body);
      assert.equal(blocked.json().code, "contributor_blocked");
      assert.equal(blocked.headers["cache-control"], "no-store");
      const invalid = await app.inject({
        url,
        headers: { ...visitor, "x-oxbow-contributor": "bad" },
      });
      assert.equal(invalid.statusCode, 400);
      assert.equal(invalid.json().code, "invalid_contributor_token");
      assert.equal(invalid.headers["cache-control"], "no-store");
      const legacy = await app.inject({ url, headers: visitor });
      assert.equal(legacy.statusCode, 200);
      assert.equal(legacy.headers["cache-control"], "no-store");
      const unblocked = await app.inject({
        method: "DELETE",
        url: "/api/v1/admin/blocked-contributors/" + id,
        headers: { ...visitor, authorization: `Bearer ${"a".repeat(64)}` },
      });
      assert.equal(unblocked.statusCode, 204);
      const allowed = await app.inject({ url, headers });
      assert.equal(allowed.statusCode, 200);
      assert.equal(allowed.headers["cache-control"], "no-store");
      if (kind === "repeat") assert.ok(allowed.json().retryAfterSeconds > 0);
      else assert.equal(allowed.json().canCreateSpots, true);
    } finally {
      await app.close();
      await f.close();
    }
  });
}
