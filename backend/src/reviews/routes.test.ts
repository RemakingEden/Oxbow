import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { readFile, writeFile, stat } from "node:fs/promises";
import { dirname, join } from "node:path";
import test from "node:test";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { PhotoFiles } from "../spots/photo_files.js";
import { SpotStorage } from "../spots/spot_storage.js";
import { ReviewStore } from "./review_store.js";
import { ReviewFiles } from "./review_files.js";
import { ReviewWorker } from "./review_worker.js";
import { ClaimStore } from "../stabilisation/claim_store.js";
import sharp from "sharp";

const testContributor = randomUUID();
const config = (root: string, enabled = false) =>
  readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    STABILISATION_ENABLED: String(enabled),
    STABILISATION_METHODS: "sift_similarity,ecc_rigid",
    SPOT_MIN_PUBLICATION_INTERVAL_SECONDS: "0",
  });

function multipart(
  image = bytes,
  captureId = randomUUID(),
  spotId = randomUUID(),
  referenceObservationId?: string,
) {
  const boundary = "rewilding-review-test";
  const metadata = {
    captureId,
    spotId,
    ...(referenceObservationId === undefined ? {} : { referenceObservationId }),
    image: {
      checksum: createHash("sha256").update(image).digest("hex"),
      length: image.length,
      mediaType: "image/jpeg",
    },
  };
  return {
    headers: {
      "x-oxbow-contributor": testContributor,
      "content-type": `multipart/form-data; boundary=${boundary}`,
    },
    payload: Buffer.concat([
      Buffer.from(
        `--${boundary}\r\nContent-Disposition: form-data; name="metadata"\r\n\r\n${JSON.stringify(metadata)}\r\n--${boundary}\r\nContent-Disposition: form-data; name="image"; filename="photo.jpg"\r\nContent-Type: image/jpeg\r\n\r\n`,
      ),
      image,
      Buffer.from(`\r\n--${boundary}--\r\n`),
    ]),
  };
}

test("a compressed project rejects an oversized review photo before staging it", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    UPLOAD_IMAGE_COMPRESSION: "true",
    UPLOAD_IMAGE_MAX_EDGE: "1000",
    UPLOAD_IMAGE_MAX_BYTES: "5242880",
  });
  const app = await createApp(f.pool, settings);
  const image = await sharp({
    create: { width: 1001, height: 900, channels: 3, background: "green" },
  })
    .jpeg()
    .toBuffer();
  const reviewId = randomUUID();
  const body = multipart(image);
  try {
    const response = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${reviewId}`,
      ...body,
      headers: { ...body.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(response.statusCode, 413, response.body);
    assert.equal(
      (
        await f.pool.query("SELECT 1 FROM review_stages WHERE review_id=$1", [
          reviewId,
        ])
      ).rowCount,
      0,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("daily limit counts review staging once for the same capture", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    PROJECT_DAILY_UPLOAD_COUNT: "1",
  });
  const app = await createApp(f.pool, settings);
  const body = multipart();
  const headers = { ...body.headers, "x-rewilding-installation": f.id };
  const url = `/api/v1/staged-photos/${randomUUID()}`;
  try {
    assert.equal(
      (await app.inject({ method: "PUT", url, ...body, headers })).statusCode,
      200,
    );
    assert.equal(
      (await app.inject({ method: "PUT", url, ...body, headers })).statusCode,
      200,
    );
    const denied = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${randomUUID()}`,
      ...multipart(),
      headers,
    });
    assert.equal(denied.statusCode, 429, denied.body);
    assert.ok(Number(denied.headers["retry-after"]) > 0);
  } finally {
    await app.close();
    await f.close();
  }
});

test("canceling a visitor review frees its daily upload slot", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    PROJECT_DAILY_UPLOAD_COUNT: "1",
  });
  const app = await createApp(f.pool, settings);
  const first = multipart();
  const firstUrl = `/api/v1/staged-photos/${randomUUID()}`;
  try {
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url: firstUrl,
          ...first,
          headers: { ...first.headers, "x-rewilding-installation": f.id },
        })
      ).statusCode,
      200,
    );
    assert.equal(
      (
        await app.inject({
          method: "DELETE",
          url: firstUrl,
          headers: { "x-rewilding-installation": f.id },
        })
      ).statusCode,
      204,
    );
    const second = multipart();
    const response = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${randomUUID()}`,
      ...second,
      headers: { ...second.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(response.statusCode, 200, response.body);
  } finally {
    await app.close();
    await f.close();
  }
});

test("cancel before stage PUT cannot consume a quota slot", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    PROJECT_DAILY_UPLOAD_COUNT: "1",
  });
  const app = await createApp(f.pool, settings);
  const canceledUrl = `/api/v1/staged-photos/${randomUUID()}`;
  try {
    assert.equal(
      (
        await app.inject({
          method: "DELETE",
          url: canceledUrl,
          headers: { "x-rewilding-installation": f.id },
        })
      ).statusCode,
      204,
    );
    const canceledBody = multipart();
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url: canceledUrl,
          ...canceledBody,
          headers: {
            ...canceledBody.headers,
            "x-rewilding-installation": f.id,
          },
        })
      ).statusCode,
      409,
    );
    const otherBody = multipart();
    const accepted = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${randomUUID()}`,
      ...otherBody,
      headers: { ...otherBody.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(accepted.statusCode, 200, accepted.body);
  } finally {
    await app.close();
    await f.close();
  }
});

test("administrator staging bypasses the daily quota without charging visitors", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    PROJECT_DAILY_UPLOAD_COUNT: "1",
  });
  const app = await createApp(f.pool, settings);
  async function stage(admin: boolean) {
    const body = multipart();
    return app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${randomUUID()}`,
      ...body,
      headers: {
        ...body.headers,
        "x-rewilding-installation": f.id,
        ...(admin ? { authorization: `Bearer ${"a".repeat(64)}` } : {}),
      },
    });
  }
  try {
    assert.equal((await stage(true)).statusCode, 200);
    assert.equal((await stage(true)).statusCode, 200);
    assert.equal((await stage(false)).statusCode, 200);
    assert.equal((await stage(false)).statusCode, 429);
  } finally {
    await app.close();
    await f.close();
  }
});

test("review with a missing reference does not consume a daily slot", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    PROJECT_DAILY_UPLOAD_COUNT: "1",
  });
  const app = await createApp(f.pool, settings);
  const bad = multipart(bytes, randomUUID(), randomUUID(), randomUUID());
  const good = multipart();
  try {
    const first = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${randomUUID()}`,
      ...bad,
      headers: { ...bad.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(first.statusCode, 404, first.body);
    const second = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${randomUUID()}`,
      ...good,
      headers: { ...good.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(second.statusCode, 200, second.body);
  } finally {
    await app.close();
    await f.close();
  }
});

test("repeat review exposes enabled methods as processing", async () => {
  const f = await fixture();
  const baseline = manifest();
  const spotId = randomUUID();
  await new SpotStorage(f.pool, new PhotoFiles(f.root)).save(
    spotId,
    baseline,
    bytes,
  );
  const app = await createApp(f.pool, config(f.root, true));
  const id = randomUUID();
  const body = multipart(bytes, randomUUID(), spotId, baseline.observationId);
  const headers = { ...body.headers, "x-rewilding-installation": f.id };
  try {
    const response = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${id}`,
      ...body,
      headers,
    });
    assert.equal(response.statusCode, 200, response.body);
    assert.deepEqual(response.json().methods, [
      { method: "sift_similarity", status: "processing" },
      { method: "ecc_rigid", status: "processing" },
    ]);
  } finally {
    await app.close();
    await f.close();
  }
});

test("confirmation links the staged JPEG and reuses finished alignment output", async () => {
  const f = await fixture();
  const baseline = manifest();
  const spotId = randomUUID();
  const captureId = randomUUID();
  const reviewId = randomUUID();
  const settings = config(f.root, true);
  settings.stabilisation.methods = ["sift_similarity"];
  await new SpotStorage(f.pool, new PhotoFiles(f.root)).save(
    spotId,
    baseline,
    bytes,
  );
  const app = await createApp(f.pool, settings);
  const body = multipart(bytes, captureId, spotId, baseline.observationId);
  const headers = { ...body.headers, "x-rewilding-installation": f.id };
  const png = Buffer.alloc(33);
  Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]).copy(png);
  png.write("IHDR", 12, "ascii");
  png.writeUInt32BE(1, 16);
  png.writeUInt32BE(1, 20);
  png[24] = 8;
  png[25] = 6;
  try {
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url: `/api/v1/staged-photos/${reviewId}`,
          ...body,
          headers,
        })
      ).statusCode,
      200,
    );
    const worker = new ReviewWorker(
      f.pool,
      new PhotoFiles(f.root),
      new ReviewFiles(f.root),
      async (_reference, _source, _method, output) => {
        await writeFile(output, png);
        return {
          status: "succeeded",
          coverage: 0.7,
          diagnostics: {
            matrix: [
              [1, 0, 0],
              [0, 1, 0],
              [0, 0, 1],
            ],
          },
        };
      },
    );
    assert.equal(await worker.processNext(), true);
    const photo = {
      ...baseline,
      observationId: captureId,
      referenceObservationId: baseline.observationId,
      spotPosition: { latitude: 54, longitude: -2 },
      locationStatus: "available",
    };
    const confirmation = { spotId, metadata: photo };
    const first = await app.inject({
      method: "POST",
      url: `/api/v1/staged-photos/${reviewId}/confirm`,
      headers: {
        "x-oxbow-contributor": testContributor,
        "x-rewilding-installation": f.id,
      },
      payload: confirmation,
    });
    assert.equal(first.statusCode, 200, first.body);
    assert.equal(first.json().publicationState, "visible");
    assert.deepEqual(
      (
        await app.inject({
          method: "POST",
          url: `/api/v1/staged-photos/${reviewId}/confirm`,
          headers: {
            "x-oxbow-contributor": testContributor,
            "x-rewilding-installation": f.id,
          },
          payload: confirmation,
        })
      ).json(),
      first.json(),
    );
    assert.equal(
      (
        await app.inject({
          method: "DELETE",
          url: `/api/v1/staged-photos/${reviewId}`,
          headers: { "x-rewilding-installation": f.id },
        })
      ).statusCode,
      204,
    );
    assert.deepEqual(
      await readFile(join(f.root, "originals", `${captureId}.jpg`)),
      bytes,
    );
    const work = (
      await f.pool.query(
        "SELECT status, output_path, output_checksum FROM stabilisation_work WHERE observation_id=$1",
        [captureId],
      )
    ).rows;
    assert.equal(work.length, 1);
    assert.equal(work[0].status, "succeeded");
    assert.deepEqual(
      await readFile(join(f.root, work[0].output_path as string)),
      png,
    );
    const derivedDirectory = dirname(
      join(f.root, work[0].output_path as string),
    );
    assert.equal((await stat(derivedDirectory)).mode & 0o777, 0o770);
    assert.equal(
      (await stat(join(f.root, "stabilised", spotId, captureId))).mode & 0o777,
      0o770,
    );
    assert.equal(
      (await stat(join(f.root, work[0].output_path as string))).nlink,
      1,
    );
    assert.equal(
      await new ClaimStore(f.pool, settings.stabilisation).claim(new Date()),
      null,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("confirmation promotes pending checks without reuploading", async () => {
  const f = await fixture();
  const baseline = manifest();
  const spotId = randomUUID();
  const captureId = randomUUID();
  const reviewId = randomUUID();
  const settings = config(f.root, true);
  settings.stabilisation.methods = ["sift_similarity"];
  await new SpotStorage(f.pool, new PhotoFiles(f.root)).save(
    spotId,
    baseline,
    bytes,
  );
  const app = await createApp(f.pool, settings);
  const body = multipart(bytes, captureId, spotId, baseline.observationId);
  try {
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url: `/api/v1/staged-photos/${reviewId}`,
          ...body,
          headers: { ...body.headers, "x-rewilding-installation": f.id },
        })
      ).statusCode,
      200,
    );
    const photo = {
      ...baseline,
      observationId: captureId,
      referenceObservationId: baseline.observationId,
      spotPosition: { latitude: 54, longitude: -2 },
      locationStatus: "available",
    };
    const result = await app.inject({
      method: "POST",
      url: `/api/v1/staged-photos/${reviewId}/confirm`,
      headers: {
        "x-oxbow-contributor": testContributor,
        "x-rewilding-installation": f.id,
      },
      payload: { spotId, metadata: photo },
    });
    assert.equal(result.statusCode, 200, result.body);
    assert.equal(result.json().publicationState, "processing");
    const rows = (
      await f.pool.query(
        "SELECT status FROM stabilisation_work WHERE observation_id=$1",
        [captureId],
      )
    ).rows;
    assert.deepEqual(
      rows.map((row) => row.status),
      ["pending"],
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("a visitor stages, inspects and cancels only the review copy", async () => {
  const f = await fixture();
  const app = await createApp(f.pool, config(f.root));
  const id = randomUUID();
  const url = `/api/v1/staged-photos/${id}`;
  const body = multipart();
  const headers = { ...body.headers, "x-rewilding-installation": f.id };
  try {
    const first = await app.inject({ method: "PUT", url, ...body, headers });
    assert.equal(first.statusCode, 200, first.body);
    assert.equal(
      (await app.inject({ method: "PUT", url, ...body, headers })).statusCode,
      200,
    );
    assert.deepEqual(
      await readFile(join(f.root, "staging", "reviews", `${id}.jpg`)),
      bytes,
    );
    assert.equal(
      (await app.inject({ url: `${url}/status`, headers })).statusCode,
      200,
    );
    assert.equal(
      (await app.inject({ url: "/api/v1/staged-photos", headers })).statusCode,
      404,
    );
    assert.equal((await app.inject({ url, headers })).statusCode, 404);
    assert.equal(
      (await app.inject({ method: "DELETE", url, headers })).statusCode,
      204,
    );
    assert.equal(
      (await app.inject({ method: "DELETE", url, headers })).statusCode,
      204,
    );
    assert.equal(
      (await app.inject({ url: `${url}/status`, headers })).statusCode,
      404,
    );
    await assert.rejects(
      readFile(join(f.root, "staging", "reviews", `${id}.jpg`)),
      { code: "ENOENT" },
    );
    assert.equal(
      (await app.inject({ method: "PUT", url, ...body, headers })).statusCode,
      409,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("staging a new spot needs no administrator credential even when publication does", async () => {
  const f = await fixture();
  const settings = config(f.root);
  settings.allowVisitorSpotCreation = false;
  const app = await createApp(f.pool, settings);
  const id = randomUUID();
  const captureId = randomUUID();
  const spotId = randomUUID();
  const body = multipart(bytes, captureId, spotId);
  try {
    const response = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${id}`,
      ...body,
      headers: { ...body.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(response.statusCode, 200, response.body);
    const metadata = { ...manifest(), observationId: captureId };
    const confirmation = { spotId, metadata };
    assert.equal(
      (
        await app.inject({
          method: "POST",
          url: `/api/v1/staged-photos/${id}/confirm`,
          headers: {
            "x-oxbow-contributor": testContributor,
            "x-rewilding-installation": f.id,
          },
          payload: confirmation,
        })
      ).statusCode,
      403,
    );
    assert.equal(
      (
        await app.inject({
          method: "POST",
          url: `/api/v1/staged-photos/${id}/confirm`,
          headers: {
            "x-oxbow-contributor": testContributor,
            "x-rewilding-installation": f.id,
            authorization: `Bearer ${"a".repeat(64)}`,
          },
          payload: confirmation,
        })
      ).statusCode,
      200,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("stage deletion rejects malformed IDs and other installations", async () => {
  const f = await fixture();
  const app = await createApp(f.pool, config(f.root));
  const id = randomUUID();
  try {
    assert.equal(
      (
        await app.inject({
          method: "DELETE",
          url: "/api/v1/staged-photos/not-a-uuid",
          headers: { "x-rewilding-installation": f.id },
        })
      ).statusCode,
      400,
    );
    assert.equal(
      (
        await app.inject({
          method: "DELETE",
          url: `/api/v1/staged-photos/${id}`,
          headers: { "x-rewilding-installation": randomUUID() },
        })
      ).statusCode,
      409,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("another installation cannot delete a staged file even with its UUID", async () => {
  const f = await fixture();
  const id = randomUUID();
  const store = new ReviewStore(f.pool, new ReviewFiles(f.root));
  try {
    await store.stage(
      id,
      f.id,
      {
        captureId: randomUUID(),
        spotId: randomUUID(),
        image: {
          checksum: createHash("sha256").update(bytes).digest("hex"),
          length: bytes.length,
          mediaType: "image/jpeg",
        },
      },
      bytes,
    );
    await assert.rejects(store.cancel(id, randomUUID()), { statusCode: 409 });
    assert.deepEqual(
      await readFile(join(f.root, "staging", "reviews", `${id}.jpg`)),
      bytes,
    );
  } finally {
    await f.close();
  }
});

test("cancel before a late PUT leaves a tombstone and never writes a review file", async () => {
  const f = await fixture();
  const app = await createApp(f.pool, config(f.root));
  const id = randomUUID();
  const url = `/api/v1/staged-photos/${id}`;
  const body = multipart();
  const headers = { ...body.headers, "x-rewilding-installation": f.id };
  try {
    assert.equal(
      (await app.inject({ method: "DELETE", url, headers })).statusCode,
      204,
    );
    assert.equal(
      (await app.inject({ method: "PUT", url, ...body, headers })).statusCode,
      409,
    );
    await assert.rejects(
      readFile(join(f.root, "staging", "reviews", `${id}.jpg`)),
      { code: "ENOENT" },
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("a conflicting retry cannot replace the staged bytes", async () => {
  const f = await fixture();
  const app = await createApp(f.pool, config(f.root));
  const id = randomUUID();
  const original = Buffer.from([255, 216, 255, 1, 2, 3, 255, 217]);
  const captureId = randomUUID();
  const spotId = randomUUID();
  const body = multipart(original, captureId, spotId);
  const headers = { ...body.headers, "x-rewilding-installation": f.id };
  try {
    const response = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${id}`,
      ...body,
      headers,
    });
    assert.equal(response.statusCode, 200);
    const wrong = multipart(
      Buffer.from([255, 216, 255, 5, 6, 7, 255, 217]),
      captureId,
      spotId,
    );
    const conflict = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${id}`,
      ...wrong,
      headers: { ...wrong.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(conflict.statusCode, 409);
    assert.deepEqual(
      await readFile(join(f.root, "staging", "reviews", `${id}.jpg`)),
      original,
    );
  } finally {
    await app.close();
    await f.close();
  }
});
