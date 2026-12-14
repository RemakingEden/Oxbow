import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { PhotoFiles } from "./photo_files.js";
import { SpotStorage } from "./spot_storage.js";
import { ObservationRemoval } from "./observation_removal.js";
import { FilesystemDerivedStorage } from "../stabilisation/derived_storage.js";
import { verifyProjectFiles } from "../maintenance/project_inventory.js";

test("administrator can permanently remove a repeat but not its first photo", async () => {
  const f = await fixture();
  const spotId = randomUUID();
  const first = manifest();
  const repeat = {
    ...manifest(),
    name: first.name,
    position: null,
    referenceObservationId: first.observationId,
    spotPosition: {
      latitude: first.position.latitude,
      longitude: first.position.longitude,
    },
    locationStatus: "unavailable",
  };
  const photos = new PhotoFiles(f.root);
  const storage = new SpotStorage(f.pool, photos);
  await storage.save(spotId, first, bytes);
  await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
  const secret = "a".repeat(64);
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: secret,
      PHOTO_DIRECTORY: f.root,
    }),
  );
  try {
    const visitor = { "x-rewilding-installation": f.id };
    const admin = { ...visitor, authorization: `Bearer ${secret}` };
    const url = `/api/v1/admin/spots/${spotId}/observations/${repeat.observationId}`;
    assert.equal(
      (await app.inject({ method: "DELETE", url, headers: visitor }))
        .statusCode,
      403,
    );
    assert.equal(
      (
        await app.inject({
          method: "DELETE",
          url: `/api/v1/admin/spots/${spotId}/observations/${first.observationId}`,
          headers: admin,
        })
      ).statusCode,
      409,
    );
    assert.equal(
      (await app.inject({ method: "DELETE", url, headers: admin })).statusCode,
      204,
    );
    assert.equal(
      (await app.inject({ method: "DELETE", url, headers: admin })).statusCode,
      204,
    );
    assert.deepEqual(
      (await storage.history(spotId)).observations.map(
        (item) => item.observationId,
      ),
      [first.observationId],
    );
    assert.equal(
      (
        await app.inject({
          url: `/api/v1/observations/${repeat.observationId}/image`,
          headers: visitor,
        })
      ).statusCode,
      404,
    );
    await assert.rejects(photos.original(repeat.observationId, repeat.image));
    await assert.rejects(
      storage.saveRepeat(spotId, repeat.observationId, repeat, bytes),
      (error: { statusCode?: number }) => error.statusCode === 410,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("failed photo deletion stays hidden and retries without losing its tombstone", async () => {
  const f = await fixture();
  try {
    const spotId = randomUUID();
    const first = manifest();
    const repeat = {
      ...manifest(),
      name: first.name,
      position: null,
      referenceObservationId: first.observationId,
      spotPosition: {
        latitude: first.position.latitude,
        longitude: first.position.longitude,
      },
      locationStatus: "unavailable",
    };
    const photos = new PhotoFiles(f.root);
    const storage = new SpotStorage(f.pool, photos);
    await storage.save(spotId, first, bytes);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    class FailingDerived extends FilesystemDerivedStorage {
      override async removeObservation(): Promise<void> {
        throw new Error("simulated derived cleanup failure");
      }
    }
    const derived = new FilesystemDerivedStorage(f.root);
    await assert.rejects(
      new ObservationRemoval(f.pool, photos, new FailingDerived(f.root)).remove(
        spotId,
        repeat.observationId,
      ),
    );
    await assert.rejects(photos.original(repeat.observationId, repeat.image));
    await verifyProjectFiles(f.pool, f.root);
    assert.equal((await storage.history(spotId)).observations.length, 1);
    await assert.rejects(
      storage.saveRepeat(spotId, repeat.observationId, repeat, bytes),
      (error: { statusCode?: number }) => error.statusCode === 410,
    );
    assert.equal(
      await new ObservationRemoval(f.pool, photos, derived).purgeDue(),
      1,
    );
    await assert.rejects(
      storage.saveRepeat(spotId, repeat.observationId, repeat, bytes),
      (error: { statusCode?: number }) => error.statusCode === 410,
    );
  } finally {
    await f.close();
  }
});
