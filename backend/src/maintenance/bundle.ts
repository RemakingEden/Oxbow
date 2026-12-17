import { constants } from "node:fs";
import { createHash } from "node:crypto";
import { open, mkdir, readdir, lstat } from "node:fs/promises";
import { dirname, join, resolve, sep } from "node:path";
import type { Pool } from "pg";
import type { Config } from "../config.js";
import { fingerprint, validId } from "../spots/manifest.js";
import {
  readProjectInventory,
  verifyProjectFiles,
  MaintenanceFailure,
} from "./project_inventory.js";
import {
  copyTree,
  readTree,
  safePath,
  syncDirectory,
  type BundleFile,
} from "./bundle_files.js";

export type PublicConfig = Pick<
  Config,
  "name" | "allowVisitorSpotCreation" | "map" | "stabilisation"
>;
interface BundleManifest {
  formatVersion: 2;
  postgresMajor: 16;
  schemaVersions: number[];
  createdAt: string;
  installationId: string;
  projectConfig: PublicConfig;
  projectDigest: string;
  counts: { baselines: number; observations: number; pending: number };
  directories: string[];
  files: BundleFile[];
}
const excluded = new Set(["manifest.json", "COMPLETE"]);
const maxBundleInventoryEntries = 250_000;
const maxBundleManifestBytes = 64 * 1024 * 1024;
const completeMarkerBytes = 65;
function check(condition: unknown, message: string): asserts condition {
  if (!condition) throw new MaintenanceFailure(message);
}
function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}
async function readSmall(path: string, maximum: number) {
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const stat = await file.stat();
    check(
      stat.isFile() && stat.size <= maximum,
      "Backup metadata exceeds limits",
    );
    return await file.readFile("utf8");
  } finally {
    await file.close();
  }
}
async function writeNew(path: string, bytes: string) {
  const file = await open(path, "wx", 0o600);
  try {
    await file.writeFile(bytes);
    await file.sync();
  } finally {
    await file.close();
  }
}
function manifestFrom(raw: string): BundleManifest {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    throw new MaintenanceFailure("Invalid backup manifest");
  }
  check(isRecord(parsed), "Invalid backup manifest");
  const manifest = parsed;
  check(
    manifest.formatVersion === 2 &&
      manifest.postgresMajor === 16 &&
      JSON.stringify(manifest.schemaVersions) ===
        "[1,2,3,4,5,6,7,8,9,10,11,12,13]",
    "Unsupported backup version",
  );
  check(
    typeof manifest.installationId === "string" &&
      validId(manifest.installationId) &&
      typeof manifest.projectDigest === "string" &&
      /^[a-f0-9]{64}$/.test(manifest.projectDigest),
    "Invalid backup identity/digest",
  );
  check(
    Array.isArray(manifest.files) && Array.isArray(manifest.directories),
    "Invalid backup inventory",
  );
  const files: unknown[] = manifest.files;
  const directories: unknown[] = manifest.directories;
  check(
    files.length <= maxBundleInventoryEntries &&
      directories.length <= maxBundleInventoryEntries,
    "Backup inventory exceeds limits",
  );
  const validatedFiles: BundleFile[] = [];
  for (const file of files) {
    check(
      isRecord(file) &&
        typeof file.path === "string" &&
        safePath(file.path) &&
        (file.path === "database.dump" || file.path.startsWith("photos/")) &&
        typeof file.length === "number" &&
        Number.isSafeInteger(file.length) &&
        file.length >= 0 &&
        typeof file.checksum === "string" &&
        /^[a-f0-9]{64}$/.test(file.checksum),
      "Unsafe backup file entry",
    );
    validatedFiles.push({
      path: file.path,
      length: file.length,
      checksum: file.checksum,
    });
  }
  check(
    files.some((file) => isRecord(file) && file.path === "database.dump"),
    "Backup database dump is missing",
  );
  for (const directory of directories)
    check(
      typeof directory === "string" &&
        safePath(directory) &&
        (directory === "photos" || directory.startsWith("photos/")),
      "Unsafe backup directory entry",
    );
  check(
    new Set(validatedFiles.map((file) => file.path)).size === files.length &&
      new Set(directories).size === directories.length,
    "Duplicate backup entries",
  );
  check(
    typeof manifest.createdAt === "string" &&
      isRecord(manifest.projectConfig) &&
      typeof manifest.projectConfig.name === "string" &&
      typeof manifest.projectConfig.allowVisitorSpotCreation === "boolean" &&
      isRecord(manifest.projectConfig.map) &&
      typeof manifest.projectConfig.map.tileUrl === "string" &&
      typeof manifest.projectConfig.map.attribution === "string" &&
      isRecord(manifest.projectConfig.stabilisation) &&
      typeof manifest.projectConfig.stabilisation.enabled === "boolean" &&
      Array.isArray(manifest.projectConfig.stabilisation.methods) &&
      typeof manifest.projectConfig.stabilisation.defaultMethod === "string",
    "Invalid backup metadata",
  );
  const counts = manifest.counts;
  check(
    isRecord(counts) &&
      ["baselines", "observations", "pending"].every(
        (key) =>
          typeof counts[key] === "number" &&
          Number.isSafeInteger(counts[key]) &&
          counts[key] >= 0,
      ),
    "Invalid backup metadata",
  );
  return manifest as unknown as BundleManifest;
}
async function validatePayload(
  root: string,
  config?: PublicConfig,
  sealed = true,
) {
  const tree = await readTree(root, excluded);
  const raw = await readSmall(
    join(root, "manifest.json"),
    maxBundleManifestBytes,
  );
  const manifest = manifestFrom(raw);
  if (sealed)
    check(
      (await readSmall(join(root, "COMPLETE"), completeMarkerBytes)) ===
        createHash("sha256").update(raw).digest("hex") + "\n",
      "Backup is incomplete or its manifest changed",
    );
  if (config)
    check(
      fingerprint(config) === fingerprint(manifest.projectConfig),
      "Target public configuration does not match the backup",
    );
  check(
    fingerprint(tree) ===
      fingerprint({ directories: manifest.directories, files: manifest.files }),
    "Backup payload is missing, modified or contains extra files",
  );
  return manifest;
}
export async function snapshotBundle(
  pool: Pool,
  photoRoot: string,
  root: string,
  projectConfig: PublicConfig,
) {
  check(
    resolve(root) !== resolve(photoRoot) &&
      !resolve(root).startsWith(resolve(photoRoot) + sep),
    "Backup cannot be inside photo storage",
  );
  check(
    JSON.stringify((await readdir(root)).sort()) === '["database.dump"]',
    "Backup output is not a new snapshot directory",
  );
  const inventory = await verifyProjectFiles(pool, photoRoot);
  const tree = await readTree(photoRoot);
  await mkdir(join(root, "photos"), { mode: 0o700 });
  await copyTree(photoRoot, join(root, "photos"), tree);
  await verifyProjectFiles(pool, join(root, "photos"));
  const payload = await readTree(root);
  const manifest: BundleManifest = {
    formatVersion: 2,
    postgresMajor: 16,
    schemaVersions: inventory.schemaVersions,
    createdAt: new Date().toISOString(),
    installationId: inventory.installationId,
    projectConfig,
    projectDigest: inventory.digest,
    counts: inventory.counts,
    directories: payload.directories,
    files: payload.files,
  };
  await writeNew(
    join(root, "manifest.json"),
    JSON.stringify(manifest, null, 2) + "\n",
  );
  await syncDirectory(root);
  return manifest;
}
export async function sealBundle(
  root: string,
  parentDirectory = dirname(root),
) {
  await validatePayload(root, undefined, false);
  const dump = await open(
    join(root, "database.dump"),
    constants.O_RDONLY | constants.O_NOFOLLOW,
  );
  try {
    await dump.sync();
  } finally {
    await dump.close();
  }
  await syncDirectory(root);
  await syncDirectory(parentDirectory);

  const raw = await readSmall(
    join(root, "manifest.json"),
    maxBundleManifestBytes,
  );
  await writeNew(
    join(root, "COMPLETE"),
    createHash("sha256").update(raw).digest("hex") + "\n",
  );
  await syncDirectory(root);
}
export async function validateBundle(root: string, config: PublicConfig) {
  return validatePayload(root, config);
}
export async function assertEmptyTarget(pool: Pool, root: string) {
  const rows = await pool.query(
    "SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname !~ '^pg_' AND n.nspname <> 'information_schema' AND c.relkind IN ('r','p','S','v','m','f') LIMIT 1",
  );
  check(
    rows.rowCount === 0,
    "Restore database is not empty; choose a fresh project",
  );
  check(
    (await readdir(root)).length === 0,
    "Restore photo volume is not empty; choose a fresh project",
  );
}
export async function installPhotos(
  pool: Pool,
  photoRoot: string,
  root: string,
  config: PublicConfig,
) {
  const manifest = await validateBundle(root, config);
  const inventory = await readProjectInventory(pool);
  check(
    inventory.digest === manifest.projectDigest &&
      inventory.installationId === manifest.installationId,
    "Restored database does not match the backup snapshot",
  );
  const owner = await lstat(photoRoot);
  check(
    owner.isDirectory() &&
      !owner.isSymbolicLink() &&
      (await readdir(photoRoot)).length === 0,
    "Restore photo volume is not empty",
  );
  await copyTree(
    join(root, "photos"),
    photoRoot,
    await readTree(join(root, "photos")),
    { uid: owner.uid, gid: owner.gid },
  );
  await verifyProjectFiles(pool, photoRoot);
  return manifest;
}
