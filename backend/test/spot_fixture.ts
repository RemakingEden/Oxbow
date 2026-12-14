import { randomUUID, createHash } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import pg from "pg";
import { migrate } from "../src/database.js";

export const bytes = Buffer.from([255, 216, 255, 224, 1, 2, 3, 255, 217]);
export function manifest() {
  return {
    observationId: randomUUID(),
    name: "Meadow edge",
    capturedAt: "2026-10-01T12:00:00.000Z",
    timezoneOffsetMinutes: 60,
    position: {
      latitude: 54,
      longitude: -2,
      accuracy: 5,
      measuredAt: "2026-10-01T11:59:58.000Z",
    },
    settings: {
      cameraName: "rear",
      lensDirection: "back",
      zoom: 1,
      orientation: "landscapeLeft",
    },
    heading: null,
    tilt: null,
    sensorStatus: "not_collected_in_this_story",
    image: {
      checksum: createHash("sha256").update(bytes).digest("hex"),
      length: bytes.length,
      mediaType: "image/jpeg",
    },
  };
}
export async function fixture(max = 10) {
  const connectionString =
    process.env.TEST_DATABASE_URL ??
    "postgres://postgres:rewilding_test@127.0.0.1:55439/rewilding_test";
  const admin = new pg.Pool({ connectionString });
  const schema = "spot_" + randomUUID().replaceAll("-", "");
  await admin.query(`CREATE SCHEMA ${schema}`);
  const pool = new pg.Pool({
    connectionString,
    max,
    options: `-c search_path=${schema}`,
    connectionTimeoutMillis: 1000,
    query_timeout: 3000,
  });
  await migrate(pool);
  const root = await mkdtemp(join(tmpdir(), "rewilding-photos-"));
  const id = (await pool.query("SELECT id FROM installation")).rows[0]
    .id as string;
  return {
    pool,
    root,
    id,
    async close() {
      await pool.end();
      await admin.query(`DROP SCHEMA ${schema} CASCADE`);
      await admin.end();
      await rm(root, { recursive: true, force: true });
    },
  };
}
