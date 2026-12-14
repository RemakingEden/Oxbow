import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { PhotoFiles } from "./photo_files.js";
import { ReviewFiles } from "../reviews/review_files.js";
import { FilesystemDerivedStorage } from "../stabilisation/derived_storage.js";
import { SpotStorage } from "./spot_storage.js";
import { SpotRemoval } from "./spot_removal.js";
import { purgeDueSpots } from "./spot_purge.js";

test("purge retries file failure, removes originals, and preserves a spot ID tombstone", async () => {
  const f = await fixture();
  try {
    const spotId = randomUUID();
    const metadata = manifest();
    const photos = new PhotoFiles(f.root);
    await new SpotStorage(f.pool, photos).save(spotId, metadata, bytes);
    const removal = new SpotRemoval(f.pool, 30);
    await removal.mark(spotId);
    await removal.requestPurge(spotId);
    class FailingPhotos extends PhotoFiles {
      override async removeOriginal(): Promise<void> {
        throw new Error("simulated deletion failure");
      }
    }
    const reviews = new ReviewFiles(f.root);
    const derived = new FilesystemDerivedStorage(f.root);
    await assert.rejects(
      purgeDueSpots(f.pool, new FailingPhotos(f.root), reviews, derived),
    );
    assert.equal(
      (
        await f.pool.query(
          "SELECT removal_state FROM spot_baselines WHERE spot_id=$1",
          [spotId],
        )
      ).rows[0].removal_state,
      "purging",
    );
    assert.deepEqual(
      await photos.original(metadata.observationId, metadata.image),
      bytes,
    );
    assert.equal(await purgeDueSpots(f.pool, photos, reviews, derived), 1);
    assert.equal(
      (
        await f.pool.query("SELECT 1 FROM spot_baselines WHERE spot_id=$1", [
          spotId,
        ])
      ).rowCount,
      0,
    );
    assert.equal(
      (
        await f.pool.query("SELECT 1 FROM purged_spots WHERE spot_id=$1", [
          spotId,
        ])
      ).rowCount,
      1,
    );
    assert.equal(
      (
        await f.pool.query(
          "SELECT 1 FROM purged_observations WHERE observation_id=$1",
          [metadata.observationId],
        )
      ).rowCount,
      1,
    );
    assert.deepEqual(await removal.requestPurge(spotId), {
      spotId,
      purging: true,
    });
    await assert.rejects(removal.restore(spotId));
    await assert.rejects(
      photos.original(metadata.observationId, metadata.image),
    );
    await assert.rejects(
      new SpotStorage(f.pool, photos).save(spotId, metadata, bytes),
    );
  } finally {
    await f.close();
  }
});

test("expired removal becomes purging and cannot be restored", async () => {
  const f = await fixture();
  try {
    const spotId = randomUUID();
    await new SpotStorage(f.pool, new PhotoFiles(f.root)).save(
      spotId,
      manifest(),
      bytes,
    );
    const removal = new SpotRemoval(f.pool, 30);
    await removal.mark(spotId);
    await f.pool.query(
      "UPDATE spot_baselines SET purge_after=clock_timestamp()-interval '1 second' WHERE spot_id=$1",
      [spotId],
    );
    await assert.rejects(removal.restore(spotId));
    assert.equal(
      await purgeDueSpots(
        f.pool,
        new PhotoFiles(f.root),
        new ReviewFiles(f.root),
        new FilesystemDerivedStorage(f.root),
      ),
      1,
    );
  } finally {
    await f.close();
  }
});
