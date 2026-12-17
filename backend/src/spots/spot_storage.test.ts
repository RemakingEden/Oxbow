import assert from "node:assert/strict";
import { test } from "node:test";
import { randomUUID } from "node:crypto";
import {
  readFile,
  writeFile,
  rm,
  readdir,
  chmod,
  stat,
} from "node:fs/promises";
import { join } from "node:path";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { PhotoFiles } from "./photo_files.js";
import { SpotStorage } from "./spot_storage.js";
import { migrate } from "../database.js";

test("durable spot preserves original and metadata; identical retry retains receipt", async () => {
  const f = await fixture();
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    const id = randomUUID(),
      metadata = manifest();
    const receipt = await storage.save(id, metadata, bytes);
    assert.equal(receipt.state, "complete");
    assert.equal(receipt.installationId, f.id);
    assert.equal(receipt.checksum, metadata.image.checksum);
    assert.deepEqual(await storage.save(id, metadata, bytes), receipt);
    assert.deepEqual((await storage.getSpot(id)).metadata, metadata);
    assert.deepEqual(
      (await storage.getImage(metadata.observationId)).bytes,
      bytes,
    );
    assert.deepEqual(
      await readFile(
        join(f.root, "originals", metadata.observationId + ".jpg"),
      ),
      bytes,
    );
    assert.equal(
      (await f.pool.query("SELECT count(*) FROM spot_baselines")).rows[0].count,
      "1",
    );
  } finally {
    await f.close();
  }
});

test("worker access preparation makes existing originals readable without changing bytes", async () => {
  const fixtureData = await fixture();
  try {
    const storage = new SpotStorage(
      fixtureData.pool,
      new PhotoFiles(fixtureData.root),
    );
    const metadata = manifest();
    await storage.save(randomUUID(), metadata, bytes);
    const originalPath = join(
      fixtureData.root,
      "originals",
      metadata.observationId + ".jpg",
    );
    assert.equal((await stat(originalPath)).mode & 0o777, 0o640);
    await chmod(originalPath, 0o600);
    await new PhotoFiles(fixtureData.root).prepareWorkerAccess();
    assert.equal((await stat(originalPath)).mode & 0o777, 0o640);
    assert.deepEqual(await readFile(originalPath), bytes);
    assert.equal(
      (await stat(join(fixtureData.root, "stabilised"))).mode & 0o777,
      0o770,
    );
  } finally {
    await fixtureData.close();
  }
});

test("conflicting spot/observation reuse never overwrites a baseline", async () => {
  const f = await fixture();
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    const id = randomUUID(),
      metadata = manifest();
    await storage.save(id, metadata, bytes);
    for (const [spot, candidate] of [
      [id, { ...metadata, name: "different" }],
      [id, manifest()],
      [randomUUID(), metadata],
    ] as const) {
      await assert.rejects(storage.save(spot, candidate, bytes), {
        statusCode: 409,
      });
    }
    assert.deepEqual((await storage.getSpot(id)).metadata, metadata);
  } finally {
    await f.close();
  }
});

for (const afterPublish of [false, true]) {
  test(`restart reconciles interruption ${afterPublish ? "after" : "before"} original publication`, async () => {
    const f = await fixture();
    class InterruptedFiles extends PhotoFiles {
      override async publish(
        staged: string,
        id: string,
        image: { checksum: string; length: number; mediaType: string },
      ) {
        if (afterPublish) await super.publish(staged, id, image);
        throw new Error("interrupted");
      }
    }
    try {
      const id = randomUUID(),
        metadata = manifest();
      await assert.rejects(
        new SpotStorage(f.pool, new InterruptedFiles(f.root)).save(
          id,
          metadata,
          bytes,
        ),
      );
      const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
      await assert.rejects(storage.getSpot(id), { statusCode: 404 });
      await storage.reconcile();
      assert.deepEqual(
        (await storage.getImage(metadata.observationId)).bytes,
        bytes,
      );
      assert.equal(
        (await storage.save(id, metadata, bytes)).observationId,
        metadata.observationId,
      );
    } finally {
      await f.close();
    }
  });
}

test("pending missing staging can be retried; corrupt final original is never overwritten", async () => {
  const f = await fixture();
  class InterruptedFiles extends PhotoFiles {
    override async publish() {
      throw new Error("interrupted");
    }
  }
  try {
    const id = randomUUID(),
      metadata = manifest();
    await assert.rejects(
      new SpotStorage(f.pool, new InterruptedFiles(f.root)).save(
        id,
        metadata,
        bytes,
      ),
    );
    for (const name of await readdir(join(f.root, "staging")))
      await rm(join(f.root, "staging", name));
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    await storage.reconcile();
    await assert.rejects(storage.getSpot(id), { statusCode: 404 });
    await storage.save(id, metadata, bytes);
    const original = join(f.root, "originals", metadata.observationId + ".jpg");
    await writeFile(original, "corrupt");
    await assert.rejects(storage.getImage(metadata.observationId), {
      statusCode: 503,
    });
    await assert.rejects(storage.save(id, metadata, bytes), {
      statusCode: 503,
    });
    assert.equal(await readFile(original, "utf8"), "corrupt");
  } finally {
    await f.close();
  }
});

test("concurrent submissions preserve one baseline and allow a later identical retry", async () => {
  const f = await fixture();
  try {
    const id = randomUUID(),
      metadata = manifest();
    const results = await Promise.allSettled(
      Array.from({ length: 5 }, () =>
        new SpotStorage(f.pool, new PhotoFiles(f.root)).save(
          id,
          metadata,
          bytes,
        ),
      ),
    );
    assert.ok(results.some((r) => r.status === "fulfilled"));
    for (const result of results)
      if (result.status === "rejected")
        assert.equal(result.reason.statusCode, 503);
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    assert.equal(
      (await storage.save(id, metadata, bytes)).observationId,
      metadata.observationId,
    );
    assert.equal(
      (await f.pool.query("SELECT count(*) FROM spot_baselines")).rows[0].count,
      "1",
    );
  } finally {
    await f.close();
  }
});

test("failed database completion retains original and reconciles without duplicate", async () => {
  const f = await fixture();
  try {
    await f.pool.query(
      `CREATE FUNCTION fail_complete() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN IF NEW.state = 'complete' THEN RAISE EXCEPTION 'interrupted'; END IF; RETURN NEW; END $$; CREATE TRIGGER fail_complete BEFORE UPDATE ON spot_baselines FOR EACH ROW EXECUTE FUNCTION fail_complete()`,
    );
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    const id = randomUUID(),
      metadata = manifest();
    await assert.rejects(storage.save(id, metadata, bytes));
    assert.deepEqual(
      await readFile(
        join(f.root, "originals", metadata.observationId + ".jpg"),
      ),
      bytes,
    );
    await f.pool.query("DROP TRIGGER fail_complete ON spot_baselines");
    await storage.reconcile();
    assert.equal((await storage.save(id, metadata, bytes)).state, "complete");
  } finally {
    await f.close();
  }
});

test("microsecond capture timestamps from existing phones survive unchanged", async () => {
  const f = await fixture();
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    const id = randomUUID(),
      metadata = { ...manifest(), capturedAt: "2026-10-01T12:00:00.154081Z" };
    await storage.save(id, metadata, bytes);
    assert.equal(
      (await storage.getSpot(id)).metadata.capturedAt,
      metadata.capturedAt,
    );
  } finally {
    await f.close();
  }
});

test("matching re-upload repairs corrupt staging without touching final originals", async () => {
  const f = await fixture();
  class InterruptedFiles extends PhotoFiles {
    override async publish() {
      throw new Error("interrupted");
    }
  }
  try {
    const id = randomUUID(),
      metadata = manifest();
    await assert.rejects(
      new SpotStorage(f.pool, new InterruptedFiles(f.root)).save(
        id,
        metadata,
        bytes,
      ),
    );
    for (const name of await readdir(join(f.root, "staging")))
      await writeFile(join(f.root, "staging", name), "corrupt");
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    await storage.save(id, metadata, bytes);
    assert.deepEqual(
      (await storage.getImage(metadata.observationId)).bytes,
      bytes,
    );
  } finally {
    await f.close();
  }
});

test("a fully occupied connection pool still acknowledges completed uploads", async () => {
  const f = await fixture(1);
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    const metadata = manifest();
    const receipt = await storage.save(randomUUID(), metadata, bytes);
    assert.equal(receipt.state, "complete");
    assert.equal(receipt.installationId, f.id);
  } finally {
    await f.close();
  }
});

test("failure to sync the parent of a new photo root prevents acknowledgement", async () => {
  const f = await fixture();
  class ParentSyncFailure extends PhotoFiles {
    protected override async syncDirectory(path: string) {
      if (path === f.root) throw new Error("parent directory sync failed");
      await super.syncDirectory(path);
    }
  }
  try {
    const storage = new SpotStorage(
      f.pool,
      new ParentSyncFailure(join(f.root, "new", "photos")),
    );
    await assert.rejects(
      storage.save(randomUUID(), manifest(), bytes),
      /parent directory sync failed/,
    );
    assert.equal(
      (await f.pool.query("SELECT count(*) FROM spot_baselines")).rows[0].count,
      "0",
    );
  } finally {
    await f.close();
  }
});

test("migration upgrades an existing installation without changing its identity", async () => {
  const f = await fixture();
  try {
    await f.pool.query(
      "DROP TABLE photo_reports; DROP TABLE blocked_contributors; DROP TABLE purged_observations; DROP TABLE purged_spots; DROP TABLE upload_reservations; DROP TABLE review_methods; DROP TABLE review_stages; DROP TABLE stabilisation_work; DROP TABLE observations; DROP TABLE spot_baselines; DELETE FROM schema_migrations WHERE version >= 2",
    );
    await migrate(f.pool);
    await migrate(f.pool);
    assert.equal(
      (await f.pool.query("SELECT id FROM installation")).rows[0].id,
      f.id,
    );
    assert.deepEqual(
      (
        await f.pool.query(
          "SELECT version FROM schema_migrations ORDER BY version",
        )
      ).rows.map((r) => r.version),
      [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13],
    );
    assert.equal(
      (await f.pool.query("SELECT count(*) FROM spot_baselines")).rows[0].count,
      "0",
    );
  } finally {
    await f.close();
  }
});
