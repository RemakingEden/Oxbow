import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { mkdir, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { test } from "node:test";
import sharp from "sharp";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { PhotoFiles } from "../spots/photo_files.js";
import { SpotStorage } from "../spots/spot_storage.js";
import { bytes, fixture, manifest } from "../../test/spot_fixture.js";
import { ClaimStore, derivedRelativePath } from "./claim_store.js";
import { WorkStore } from "./work_store.js";
import { MemoryS3 } from "../../test/memory_s3.js";
import { S3PhotoStorage } from "../spots/s3_photo_storage.js";
import { S3ReviewStorage } from "../reviews/s3_review_storage.js";
import { S3DerivedStorage } from "./s3_derived_storage.js";

function repeatOf(base: ReturnType<typeof manifest>) {
  return {
    ...manifest(),
    name: base.name,
    position: null,
    referenceObservationId: base.observationId,
    spotPosition: {
      latitude: base.position.latitude,
      longitude: base.position.longitude,
    },
    locationStatus: "unavailable",
  };
}

test("S3 project serves verified alignment and invalidates a missing derived image", async () => {
  const installation = await fixture();
  const s3 = new MemoryS3();
  const config = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_STORAGE: "s3",
    S3_BUCKET: "arta-test-photos",
    AWS_REGION: "eu-west-2",
    STABILISATION_ENABLED: "true",
    STABILISATION_METHODS: "sift_similarity",
  });
  const photos = new S3PhotoStorage(s3.asClient(), "arta-test-photos");
  const reviews = new S3ReviewStorage(s3.asClient(), "arta-test-photos");
  const derived = new S3DerivedStorage(s3.asClient(), "arta-test-photos");
  const app = await createApp(
    installation.pool,
    config,
    photos,
    reviews,
    derived,
  );
  try {
    const spotId = randomUUID();
    const baseline = manifest();
    const storage = new SpotStorage(
      installation.pool,
      photos,
      config.stabilisation,
    );
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    const claim = await new ClaimStore(
      installation.pool,
      config.stabilisation,
    ).claim(new Date(Date.now() + 1000));
    assert.ok(claim);
    const png = await sharp({
      create: {
        width: 2,
        height: 2,
        channels: 4,
        background: { r: 20, g: 80, b: 40, alpha: 0.5 },
      },
    })
      .png()
      .toBuffer();
    const path = derivedRelativePath(claim);
    const checksum = createHash("sha256").update(png).digest("hex");
    await derived.put(path, png, checksum);
    await new ClaimStore(installation.pool, config.stabilisation).finish(
      claim,
      {
        kind: "succeeded",
        path,
        checksum,
        length: png.length,
        coverage: 0.9,
        diagnostics: {},
      },
    );
    const url = `/api/v1/observations/${repeat.observationId}/stabilised/sift_similarity/image`;
    const headers = { "x-rewilding-installation": installation.id };
    const image = await app.inject({ url, headers });
    assert.equal(image.statusCode, 200, image.body);
    assert.deepEqual(image.rawPayload, png);
    const webp = await app.inject({ url: `${url}?format=webp`, headers });
    assert.equal(webp.statusCode, 200, webp.body);
    assert.match(webp.headers["content-type"] as string, /^image\/webp/);
    assert.equal(
      webp.headers["x-arta-image-sha256"],
      createHash("sha256").update(webp.rawPayload).digest("hex"),
    );
    assert.equal((await sharp(webp.rawPayload).metadata()).hasAlpha, true);
    assert.equal(
      (await app.inject({ url: `${url}?format=jpeg`, headers })).statusCode,
      400,
    );
    s3.objects.delete(path);
    assert.equal((await app.inject({ url, headers })).statusCode, 503);
    assert.equal((await app.inject({ url, headers })).statusCode, 404);
  } finally {
    await app.close();
    await installation.close();
  }
});

test("status and verified image routes keep processing uploads private and scope methods", async () => {
  const installation = await fixture();
  const config = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: installation.root,
    STABILISATION_ENABLED: "true",
    STABILISATION_METHODS: "sift_similarity,ecc_rigid",
    STABILISATION_DEFAULT: "sift_similarity",
  });
  const app = await createApp(installation.pool, config);
  try {
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
      config.stabilisation,
    );
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    const headers = { "x-rewilding-installation": installation.id };
    const publicationUrl = `/api/v1/observations/${repeat.observationId}/publication`;
    assert.equal(
      (await app.inject({ url: publicationUrl, headers })).json()
        .publicationState,
      "processing",
    );
    const statusUrl = `/api/v1/spots/${spotId}/stabilisation`;
    assert.equal((await app.inject(statusUrl)).statusCode, 400);
    assert.equal(
      (
        await app.inject({
          url: statusUrl,
          headers: { "x-rewilding-installation": randomUUID() },
        })
      ).statusCode,
      409,
    );
    const hidden = await app.inject({ url: statusUrl, headers });
    assert.equal(hidden.statusCode, 200);
    assert.deepEqual(
      hidden
        .json()
        .observations.map(
          (row: { observationId: string }) => row.observationId,
        ),
      [baseline.observationId],
    );
    assert.deepEqual(hidden.json().methods, ["sift_similarity", "ecc_rigid"]);
    assert.equal(hidden.json().defaultMethod, "sift_similarity");
    const claims = new ClaimStore(installation.pool, config.stabilisation);
    const claimTime = new Date(Date.now() + 1000);
    const first = await claims.claim(claimTime);
    assert.ok(first);
    const png = Buffer.from(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg==",
      "base64",
    );
    const path = derivedRelativePath(first);
    await mkdir(dirname(join(installation.root, path)), { recursive: true });
    await writeFile(join(installation.root, path), png);
    assert.equal(
      await claims.finish(first, {
        kind: "succeeded",
        path,
        checksum: createHash("sha256").update(png).digest("hex"),
        length: png.length,
        coverage: 0.9,
        diagnostics: {},
      }),
      true,
    );
    const second = await claims.claim(claimTime);
    assert.ok(second);
    assert.equal(
      await claims.finish(second, {
        kind: "rejected",
        code: "insufficient_features",
      }),
      true,
    );
    const visible = (await app.inject({ url: statusUrl, headers })).json();
    assert.equal(
      (await app.inject({ url: publicationUrl, headers })).json()
        .publicationState,
      "visible",
    );
    const result = visible.observations.find(
      (row: { observationId: string }) =>
        row.observationId === repeat.observationId,
    );
    assert.equal(result.methods.sift_similarity.state, "ready");
    assert.equal(result.methods.ecc_rigid.state, "failed");
    const imageUrl = `/api/v1/observations/${repeat.observationId}/stabilised/sift_similarity/image`;
    const image = await app.inject({ url: imageUrl, headers });
    assert.equal(image.statusCode, 200, image.body);
    assert.deepEqual(image.rawPayload, png);
    assert.equal(
      (
        await app.inject({
          url: `/api/v1/observations/${repeat.observationId}/stabilised/sift_perspective/image`,
          headers,
        })
      ).statusCode,
      404,
    );
    await writeFile(join(installation.root, path), "corrupt");
    assert.equal(
      (await app.inject({ url: imageUrl, headers })).statusCode,
      503,
    );
    assert.equal(
      (await app.inject({ url: imageUrl, headers })).statusCode,
      404,
    );
  } finally {
    await app.close();
    await installation.close();
  }
});

test("a backfilling method is unavailable until every published repeat is terminal", async () => {
  const installation = await fixture();
  const config = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: installation.root,
    STABILISATION_ENABLED: "true",
    STABILISATION_METHODS: "sift_similarity",
    STABILISATION_DEFAULT: "sift_similarity",
  });
  const app = await createApp(installation.pool, config);
  try {
    const spotId = randomUUID();
    const baseline = manifest();
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
    );
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    await new WorkStore(installation.pool, config.stabilisation).reconcile(
      new Date(),
    );
    const url = `/api/v1/spots/${spotId}/stabilisation`;
    const headers = { "x-rewilding-installation": installation.id };
    const pending = (await app.inject({ url, headers })).json();
    assert.deepEqual(pending.methods, []);
    assert.equal(pending.defaultMethod, "original");
    const claim = await new ClaimStore(
      installation.pool,
      config.stabilisation,
    ).claim(new Date(Date.now() + 1000));
    assert.ok(claim);
    await new ClaimStore(installation.pool, config.stabilisation).finish(
      claim,
      {
        kind: "rejected",
        code: "insufficient_features",
      },
    );
    const terminal = (await app.inject({ url, headers })).json();
    assert.deepEqual(terminal.methods, ["sift_similarity"]);
    assert.equal(terminal.defaultMethod, "sift_similarity");
    assert.equal(
      terminal.observations.find(
        (row: { observationId: string }) =>
          row.observationId === repeat.observationId,
      ).methods.sift_similarity.state,
      "failed",
    );
  } finally {
    await app.close();
    await installation.close();
  }
});
