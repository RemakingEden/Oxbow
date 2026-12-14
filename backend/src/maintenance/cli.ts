import pg from "pg";
import { verifyComposeContract } from "./compose_contract.js";
import { chown } from "node:fs/promises";
import { join } from "node:path";
import { readConfig } from "../config.js";
import { MaintenanceFailure } from "./project_inventory.js";
import { readTree, syncDirectory } from "./bundle_files.js";
import {
  assertEmptyTarget,
  installPhotos,
  sealBundle,
  snapshotBundle,
  validateBundle,
} from "./bundle.js";

let pool: pg.Pool | undefined;
try {
  const action = process.argv[2],
    root = process.env.BACKUP_DIRECTORY ?? "/backup";
  if (
    ![
      "snapshot",
      "seal",
      "validate",
      "preflight",
      "install",
      "deployment",
    ].includes(action ?? "")
  )
    throw new MaintenanceFailure("Unknown maintenance action");
  if (action === "deployment") {
    let input = "";
    for await (const chunk of process.stdin) {
      input += chunk;
      if (input.length > 1024 * 1024)
        throw new MaintenanceFailure("Compose configuration exceeds limits");
    }
    verifyComposeContract(JSON.parse(input));
  } else if (action === "seal")
    await sealBundle(root, process.env.BACKUP_PARENT_DIRECTORY);
  else {
    const config = readConfig(process.env),
      publicConfig = {
        name: config.name,
        allowVisitorSpotCreation: config.allowVisitorSpotCreation,
        map: config.map,
        stabilisation: config.stabilisation,
      };
    if (action === "validate") await validateBundle(root, publicConfig);
    else {
      pool = new pg.Pool({
        connectionString: config.databaseUrl,
        connectionTimeoutMillis: 5000,
        query_timeout: 30000,
      });
      if (action === "snapshot")
        await snapshotBundle(pool, config.photoDirectory, root, publicConfig);
      if (action === "preflight") {
        await validateBundle(root, publicConfig);
        await assertEmptyTarget(pool, config.photoDirectory);
      }
      if (action === "install")
        await installPhotos(pool, config.photoDirectory, root, publicConfig);
    }
  }
  if (action === "snapshot" || action === "seal") {
    const uid = process.env.BACKUP_UID,
      gid = process.env.BACKUP_GID;
    if (uid !== undefined || gid !== undefined) {
      if (!/^\d+$/.test(uid ?? "") || !/^\d+$/.test(gid ?? ""))
        throw new MaintenanceFailure("Invalid backup ownership");
      const tree = await readTree(root);
      for (const path of [
        ...tree.files.map((file) => file.path),
        ...tree.directories,
      ])
        await chown(join(root, path), Number(uid), Number(gid));
      await chown(root, Number(uid), Number(gid));
      await syncDirectory(root);
    }
  }
  console.log(`Maintenance ${action} verified`);
} catch (error) {
  console.error(
    error instanceof MaintenanceFailure
      ? error.message
      : "Project maintenance failed; check storage, permissions, configuration and database connectivity. Data was retained.",
  );
  process.exitCode = 1;
} finally {
  await pool?.end();
}
