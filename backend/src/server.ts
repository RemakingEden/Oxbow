import { PhotoFiles } from "./spots/photo_files.js";
import { SpotStorage } from "./spots/spot_storage.js";
import pg from "pg";
import { createApp } from "./app.js";
import { readConfig } from "./config.js";
import { migrate } from "./database.js";
import { closeServer } from "./server_shutdown.js";
import { WorkStore } from "./stabilisation/work_store.js";
import { createStorage } from "./storage/create_storage.js";
import { removeExpiredReviews } from "./reviews/review_cleanup.js";
import { purgeDueSpots } from "./spots/spot_purge.js";
import { ObservationRemoval } from "./spots/observation_removal.js";

const reconciliationIntervalMilliseconds = 60_000;
const localReviewCleanupIntervalMilliseconds = 15 * 60_000;
const s3ReviewCleanupIntervalMilliseconds = 60 * 60_000;

const config = readConfig(process.env);
const pool = new pg.Pool({
  connectionString: config.databaseUrl,
  connectionTimeoutMillis: config.databaseTimeoutMilliseconds,
  query_timeout: config.databaseTimeoutMilliseconds,
});
pool.on("error", () => {
  console.error("Database connection interrupted");
});
let startupStep = "database migration";
try {
  await migrate(pool);
  startupStep = "photo storage initialization";
  const {
    photos: files,
    reviews: reviewFiles,
    derived,
  } = createStorage(config);
  if (config.stabilisation.enabled && files instanceof PhotoFiles)
    await files.prepareWorkerAccess();
  await new SpotStorage(pool, files, config.stabilisation).reconcile();
  startupStep = "stabilisation reconciliation";
  const workStore = new WorkStore(pool, config.stabilisation);
  await workStore.reconcile(new Date());
  startupStep = "review cleanup";
  await removeExpiredReviews(pool, reviewFiles, new Date());
  startupStep = "spot removal cleanup";
  await purgeDueSpots(pool, files, reviewFiles, derived);
  const observationRemoval = new ObservationRemoval(pool, files, derived);
  startupStep = "photograph removal cleanup";
  await observationRemoval.purgeDue();
  startupStep = "HTTP listener";
  const app = await createApp(pool, config, files, reviewFiles);
  await app.listen({ host: "0.0.0.0", port: config.port });
  let reconciliation: Promise<void> | undefined;
  let reviewCleanup: Promise<number> | undefined;
  let spotCleanup: Promise<number> | undefined;
  let observationCleanup: Promise<number> | undefined;
  const reconcileWork = () => {
    if (reconciliation) return;
    reconciliation = workStore
      .reconcile(new Date())
      .catch(() => {
        console.error(
          "Stabilisation reconciliation failed; retrying next interval",
        );
      })
      .finally(() => {
        reconciliation = undefined;
      });
  };
  const timer = config.stabilisation.enabled
    ? setInterval(reconcileWork, reconciliationIntervalMilliseconds)
    : undefined;
  const reviewTimer = setInterval(
    () => {
      if (reviewCleanup) return;
      reviewCleanup = removeExpiredReviews(pool, reviewFiles, new Date())
        .catch(() => {
          console.error(
            "Review staging cleanup failed; retrying next interval",
          );
          return 0;
        })
        .finally(() => {
          reviewCleanup = undefined;
        });
    },
    config.photoStorage.kind === "s3"
      ? s3ReviewCleanupIntervalMilliseconds
      : localReviewCleanupIntervalMilliseconds,
  );
  const spotTimer = setInterval(() => {
    if (spotCleanup) return;
    spotCleanup = purgeDueSpots(pool, files, reviewFiles, derived)
      .catch(() => {
        console.error("Spot removal cleanup failed; retrying next interval");
        return 0;
      })
      .finally(() => {
        spotCleanup = undefined;
      });
  }, 60_000);
  const observationTimer = setInterval(() => {
    if (observationCleanup) return;
    observationCleanup = observationRemoval
      .purgeDue()
      .catch(() => {
        console.error(
          "Photograph removal cleanup failed; retrying next interval",
        );
        return 0;
      })
      .finally(() => {
        observationCleanup = undefined;
      });
  }, 60_000);
  for (const signal of ["SIGTERM", "SIGINT"]) {
    process.once(signal, () => {
      if (timer) clearInterval(timer);
      clearInterval(reviewTimer);
      clearInterval(spotTimer);
      clearInterval(observationTimer);
      void (async () => {
        await reconciliation;
        await reviewCleanup;
        await spotCleanup;
        await observationCleanup;
        await closeServer(app, pool);
      })().catch(() => {
        console.error("Project API shutdown failed");
        process.exitCode = 1;
      });
    });
  }
  console.log(`Project API listening on port ${config.port}`);
} catch (error) {
  const code =
    error && typeof error === "object" && "code" in error
      ? error.code
      : undefined;
  const safeCode =
    typeof code === "string" && /^[A-Z0-9_]{1,80}$/.test(code)
      ? code
      : "unknown";
  console.error(
    `Project API startup failed during ${startupStep} (${safeCode})`,
  );
  await pool.end();
  process.exitCode = 1;
}
