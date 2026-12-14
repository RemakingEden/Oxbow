import assert from "node:assert/strict";
import { test, mock } from "node:test";
import pg from "pg";
import { randomUUID, createHash } from "node:crypto";
import {
  mkdtemp,
  mkdir,
  writeFile,
  readFile,
  rm,
  symlink,
  readdir,
  open,
  stat,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { SpotStorage } from "../spots/spot_storage.js";
import { PhotoFiles } from "../spots/photo_files.js";
import { WorkStore } from "../stabilisation/work_store.js";
import {
  ClaimStore,
  derivedRelativePath,
} from "../stabilisation/claim_store.js";
import {
  readProjectInventory,
  verifyProjectFiles,
  MaintenanceFailure,
} from "./project_inventory.js";
import {
  snapshotBundle,
  sealBundle,
  validateBundle,
  installPhotos,
  assertEmptyTarget,
} from "./bundle.js";

const config = {
  name: "Meadow",
  allowVisitorSpotCreation: false,
  map: {
    tileUrl: "https://tile.openstreetmap.org/{z}/{x}/{y}.png",
    attribution: "OSM",
  },
  stabilisation: {
    enabled: false,
    methods: [],
    defaultMethod: "original",
  },
};
async function setup() {
  const f = await fixture(),
    bundle = await mkdtemp(join(tmpdir(), "rewilding-bundle-")),
    target = await mkdtemp(join(tmpdir(), "rewilding-restore-"));
  const storage = new SpotStorage(f.pool, new PhotoFiles(f.root)),
    spot = randomUUID(),
    base = manifest();
  await storage.save(spot, base, bytes);
  await f.pool.query(
    "UPDATE spot_baselines SET received_at='2026-11-01T12:00:00.123456Z'",
  );
  await f.pool.query(
    "UPDATE observations SET received_at='2026-11-01T12:00:00.123456Z'",
  );
  await writeFile(join(bundle, "database.dump"), "test dump");
  return {
    ...f,
    bundle,
    target,
    storage,
    spot,
    base,
    async close() {
      await f.close();
      await rm(bundle, { recursive: true, force: true });
      await rm(target, { recursive: true, force: true });
    },
  };
}
test("inventory preserves exact facts and rejects baseline mirror disagreement", async () => {
  const f = await setup();
  try {
    const a = await readProjectInventory(f.pool);
    assert.equal(a.installationId, f.id);
    assert.equal(
      a.observations[0]!.received_at,
      "2026-11-01T12:00:00.123456+00:00",
    );
    assert.equal((await readProjectInventory(f.pool)).digest, a.digest);
    await f.pool.query(
      "UPDATE observations SET received_at=received_at+interval '1 microsecond'",
    );
    await assert.rejects(readProjectInventory(f.pool));
  } finally {
    await f.close();
  }
});
test("sealed bundle retains staged orphans, empty directories and all originals", async () => {
  const f = await setup();
  try {
    await mkdir(join(f.root, "empty"));
    await writeFile(join(f.root, "staging", "orphan.part"), "keep me");
    const a = await snapshotBundle(f.pool, f.root, f.bundle, config);
    await assert.rejects(validateBundle(f.bundle, config));
    await sealBundle(f.bundle);
    const b = await validateBundle(f.bundle, config);
    assert.equal(a.projectDigest, b.projectDigest);
    assert.equal(b.installationId, f.id);
    await installPhotos(f.pool, f.target, f.bundle, config);
    assert.deepEqual(
      await readFile(
        join(f.target, "originals", f.base.observationId + ".jpg"),
      ),
      bytes,
    );
    assert.equal(
      await readFile(join(f.target, "staging", "orphan.part"), "utf8"),
      "keep me",
    );
    assert.deepEqual(await readdir(join(f.target, "empty")), []);
    await assert.rejects(installPhotos(f.pool, f.target, f.bundle, config));
    await assert.rejects(snapshotBundle(f.pool, f.root, f.bundle, config));
  } finally {
    await f.close();
  }
});
test("a bundle verifies derived pixels and restores worker-readable folders", async () => {
  const f = await setup();
  try {
    const enabled = {
      ...config,
      stabilisation: {
        enabled: true,
        methods: ["sift_similarity"] as const,
        defaultMethod: "original" as const,
      },
    };
    const repeat = {
      ...manifest(),
      name: f.base.name,
      position: null,
      referenceObservationId: f.base.observationId,
      spotPosition: {
        latitude: f.base.position.latitude,
        longitude: f.base.position.longitude,
      },
      locationStatus: "unavailable",
    };
    await f.storage.saveRepeat(f.spot, repeat.observationId, repeat, bytes);
    await new WorkStore(f.pool, enabled.stabilisation).reconcile(new Date());
    const claim = await new ClaimStore(f.pool, enabled.stabilisation).claim(
      new Date(Date.now() + 1000),
    );
    assert.ok(claim);
    const image = Buffer.from(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg==",
      "base64",
    );
    const relative = derivedRelativePath(claim);
    await mkdir(dirname(join(f.root, relative)), { recursive: true });
    await writeFile(join(f.root, relative), image);
    assert.equal(
      await new ClaimStore(f.pool, enabled.stabilisation).finish(claim, {
        kind: "succeeded",
        path: relative,
        checksum: createHash("sha256").update(image).digest("hex"),
        length: image.length,
        coverage: 1,
        diagnostics: {},
      }),
      true,
    );
    await snapshotBundle(f.pool, f.root, f.bundle, enabled);
    await sealBundle(f.bundle);
    await assert.rejects(validateBundle(f.bundle, config), MaintenanceFailure);
    await installPhotos(f.pool, f.target, f.bundle, enabled);
    assert.deepEqual(await readFile(join(f.target, relative)), image);
    assert.equal(
      (await stat(dirname(join(f.target, relative)))).mode & 0o777,
      0o770,
    );
    assert.equal((await stat(join(f.target, "originals"))).mode & 0o777, 0o750);
    await writeFile(join(f.root, relative), "corrupt");
    await assert.rejects(
      verifyProjectFiles(f.pool, f.root),
      MaintenanceFailure,
    );
  } finally {
    await f.close();
  }
});
test("missing, modified and extra backup payloads are rejected", async () => {
  const f = await setup();
  try {
    await snapshotBundle(f.pool, f.root, f.bundle, config);
    await sealBundle(f.bundle);
    await writeFile(join(f.bundle, "database.dump"), "truncated");
    await assert.rejects(validateBundle(f.bundle, config));
    await writeFile(join(f.bundle, "database.dump"), "test dump");
    await writeFile(join(f.bundle, "extra"), "unexpected");
    await assert.rejects(validateBundle(f.bundle, config));
    await rm(join(f.bundle, "extra"));
    await rm(
      join(f.bundle, "photos", "originals", f.base.observationId + ".jpg"),
    );
    await assert.rejects(validateBundle(f.bundle, config));
  } finally {
    await f.close();
  }
});
test("unsafe paths, symbolic links, configuration and restored database mismatches are refused", async () => {
  const f = await setup();
  try {
    await symlink("/tmp", join(f.root, "escape"));
    await assert.rejects(snapshotBundle(f.pool, f.root, f.bundle, config));
    await rm(join(f.root, "escape"));
    await rm(join(f.bundle, "photos"), { recursive: true, force: true });
    await snapshotBundle(f.pool, f.root, f.bundle, config);
    await sealBundle(f.bundle);
    await assert.rejects(
      validateBundle(f.bundle, { ...config, name: "Different" }),
    );
    const raw = await readFile(join(f.bundle, "manifest.json"), "utf8"),
      m = JSON.parse(raw);
    m.files[0].path = "../escape";
    const altered = JSON.stringify(m);
    await writeFile(join(f.bundle, "manifest.json"), altered);
    await writeFile(
      join(f.bundle, "COMPLETE"),
      createHash("sha256").update(altered).digest("hex") + "\n",
    );
    await assert.rejects(validateBundle(f.bundle, config));
    await writeFile(join(f.bundle, "manifest.json"), raw);
    await writeFile(
      join(f.bundle, "COMPLETE"),
      createHash("sha256").update(raw).digest("hex") + "\n",
    );
    await f.pool.query("UPDATE installation SET id=$1", [randomUUID()]);
    await assert.rejects(installPhotos(f.pool, f.target, f.bundle, config));
    assert.deepEqual(await readdir(f.target), []);
  } finally {
    await f.close();
  }
});
test("backup validation rejects malformed manifest shapes as maintenance failures", async () => {
  const snapshot = await setup();
  try {
    await snapshotBundle(snapshot.pool, snapshot.root, snapshot.bundle, config);
    await sealBundle(snapshot.bundle);
    const original = JSON.parse(
      await readFile(join(snapshot.bundle, "manifest.json"), "utf8"),
    ) as Record<string, unknown>;
    for (const invalid of [
      null,
      [],
      { ...original, files: [42] },
      { ...original, counts: null },
      "not-json",
    ]) {
      const raw = invalid === "not-json" ? "not-json" : JSON.stringify(invalid);
      await writeFile(join(snapshot.bundle, "manifest.json"), raw);
      await writeFile(
        join(snapshot.bundle, "COMPLETE"),
        createHash("sha256").update(raw).digest("hex") + "\n",
      );
      await assert.rejects(
        validateBundle(snapshot.bundle, config),
        MaintenanceFailure,
      );
    }
  } finally {
    await snapshot.close();
  }
});
test("pending verification follows publish precedence and never replaces corrupt originals", async () => {
  const f = await setup();
  class Interrupted extends PhotoFiles {
    override async publish() {
      throw new Error("interrupted");
    }
  }
  try {
    const id = randomUUID(),
      next = {
        ...manifest(),
        observationId: id,
        name: f.base.name,
        position: null,
        referenceObservationId: f.base.observationId,
        spotPosition: { latitude: 54, longitude: -2 },
        locationStatus: "unavailable",
      };
    await assert.rejects(
      new SpotStorage(f.pool, new Interrupted(f.root)).saveRepeat(
        f.spot,
        id,
        next,
        bytes,
      ),
    );
    await verifyProjectFiles(f.pool, f.root);
    await writeFile(join(f.root, "originals", id + ".jpg"), "corrupt");
    await assert.rejects(verifyProjectFiles(f.pool, f.root));
    assert.equal(
      await readFile(join(f.root, "originals", id + ".jpg"), "utf8"),
      "corrupt",
    );
    await rm(join(f.root, "originals", id + ".jpg"));
    await f.storage.reconcile();
    await verifyProjectFiles(f.pool, f.root);
    await writeFile(
      join(f.root, "originals", f.base.observationId + ".jpg"),
      "corrupt",
    );
    await assert.rejects(verifyProjectFiles(f.pool, f.root));
  } finally {
    await f.close();
  }
});
test("restore preflight refuses any existing database relation or photo data", async () => {
  const f = await setup();
  const name = "empty_" + randomUUID().replaceAll("-", "");
  await f.pool.query(`CREATE DATABASE ${name}`);
  const url = new URL(
    process.env.TEST_DATABASE_URL ??
      "postgres://postgres:rewilding_test@127.0.0.1:55439/rewilding_test",
  );
  url.pathname = "/" + name;
  const empty = new pg.Pool({ connectionString: url.toString() });
  try {
    await assert.rejects(assertEmptyTarget(f.pool, f.target));
    await assertEmptyTarget(empty, f.target);
    await writeFile(join(f.target, "keep"), "existing");
    await assert.rejects(assertEmptyTarget(empty, f.target));
    assert.equal(await readFile(join(f.target, "keep"), "utf8"), "existing");
  } finally {
    await empty.end();
    await f.pool.query(`DROP DATABASE ${name}`);
    await f.close();
  }
});
test("backup manifest and completion seal cannot be symbolic links", async () => {
  const f = await setup();
  try {
    await snapshotBundle(f.pool, f.root, f.bundle, config);
    await sealBundle(f.bundle);
    for (const name of ["manifest.json", "COMPLETE"]) {
      const content = await readFile(join(f.bundle, name));
      const outside = join(f.target, name);
      await writeFile(outside, content);
      await rm(join(f.bundle, name));
      await symlink(outside, join(f.bundle, name));
      await assert.rejects(validateBundle(f.bundle, config));
      await rm(join(f.bundle, name));
      await writeFile(join(f.bundle, name), content);
    }
  } finally {
    await f.close();
  }
});

for (const boundary of ["database dump", "backup parent"]) {
  test(`failed ${boundary} flush prevents a completion seal`, async () => {
    const f = await setup();
    try {
      await snapshotBundle(f.pool, f.root, f.bundle, config);
      const path =
        boundary === "database dump"
          ? join(f.bundle, "database.dump")
          : join(f.bundle, "..");
      const handle = await open(path, "r"),
        stat = await handle.stat(),
        prototype = Object.getPrototypeOf(handle),
        sync = prototype.sync;
      await handle.close();
      const stub = mock.method(prototype, "sync", async function () {
        const current = await this.stat();
        if (current.ino === stat.ino && current.dev === stat.dev)
          throw new Error("simulated flush failure");
        return sync.call(this);
      });
      try {
        await assert.rejects(sealBundle(f.bundle));
        await assert.rejects(readFile(join(f.bundle, "COMPLETE")));
      } finally {
        stub.mock.restore();
      }
    } finally {
      await f.close();
    }
  });
}
test("restore refuses relations outside the search path", async () => {
  const connectionString =
    process.env.TEST_DATABASE_URL ??
    "postgres://postgres:rewilding_test@127.0.0.1:55439/rewilding_test";
  const admin = new pg.Pool({ connectionString }),
    name = "restore_" + randomUUID().replaceAll("-", "");
  await admin.query(`CREATE DATABASE ${name}`);
  const url = new URL(connectionString);
  url.pathname = "/" + name;
  const pool = new pg.Pool({ connectionString: url.toString() });
  const target = await mkdtemp(join(tmpdir(), "restore-nonempty-"));
  try {
    await pool.query(
      "CREATE SCHEMA existing_data; CREATE TABLE existing_data.records (value text); INSERT INTO existing_data.records VALUES ('keep')",
    );
    await assert.rejects(assertEmptyTarget(pool, target));
    assert.equal(
      (await pool.query("SELECT value FROM existing_data.records")).rows[0]
        .value,
      "keep",
    );
  } finally {
    await pool.end();
    await admin.query(`DROP DATABASE ${name}`);
    await admin.end();
    await rm(target, { recursive: true, force: true });
  }
});
