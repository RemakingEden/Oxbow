import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { S3Client } from "@aws-sdk/client-s3";
import pg from "pg";
import {
  readDatabaseUrl,
  readPhotoStorage,
  readStabilisation,
} from "../config.js";
import { ReviewFiles } from "../reviews/review_files.js";
import { ReviewWorker } from "../reviews/review_worker.js";
import { S3ReviewWorker } from "../reviews/s3_review_worker.js";
import { S3ReviewStorage } from "../reviews/s3_review_storage.js";
import { PhotoFiles } from "../spots/photo_files.js";
import { S3PhotoStorage } from "../spots/s3_photo_storage.js";
import { removeAbandonedAttempts } from "./attempt_cleanup.js";
import { ClaimStore } from "./claim_store.js";
import { FilesystemDerivedStorage } from "./derived_storage.js";
import { processClaim, type ClaimProcessor } from "./process_claim.js";
import { parseProcessorResult } from "./processor_result.js";
import { S3DerivedStorage } from "./s3_derived_storage.js";
import { workerErrorDetails } from "./worker_diagnostics.js";

const executeFile = promisify(execFile);
const processorScript = fileURLToPath(
  new URL("../../stabilisation/align.py", import.meta.url),
);
const processorTimeoutMilliseconds = 120_000;
const idlePollMilliseconds = 2_000;
const metricsIntervalMilliseconds = 60_000;

const runProcessor =
  (pythonBinary: string): ClaimProcessor =>
  async (referencePath, sourcePath, method, outputPath) => {
    const { stdout } = await executeFile(
      pythonBinary,
      [
        processorScript,
        "--reference",
        referencePath,
        "--source",
        sourcePath,
        "--method",
        method,
        "--output",
        outputPath,
      ],
      {
        timeout: processorTimeoutMilliseconds,
        killSignal: "SIGKILL",
        maxBuffer: 16 * 1024,
      },
    );
    return parseProcessorResult(JSON.parse(stdout) as unknown);
  };

async function main(): Promise<void> {
  console.log(JSON.stringify({ event: "stabilisation_worker_starting" }));
  process.umask(0o007);
  const databaseUrl = readDatabaseUrl(process.env);
  const stabilisation = readStabilisation(process.env);
  const photoStorage = readPhotoStorage(process.env);
  const pythonBinary =
    process.env.PROCESSOR_PYTHON ?? "/opt/rewilding-python/bin/python";
  const pool = new pg.Pool({
    connectionString: databaseUrl,
    connectionTimeoutMillis: 5000,
    query_timeout: 5000,
  });
  pool.on("error", () =>
    console.error("Worker database connection interrupted"),
  );
  const claims = new ClaimStore(pool, stabilisation);
  const processor = runProcessor(pythonBinary);
  const photos =
    photoStorage.kind === "s3"
      ? new S3PhotoStorage(
          new S3Client({ region: photoStorage.region }),
          photoStorage.bucket,
        )
      : new PhotoFiles(photoStorage.directory);
  const derived =
    photoStorage.kind === "s3"
      ? new S3DerivedStorage(
          new S3Client({ region: photoStorage.region }),
          photoStorage.bucket,
        )
      : new FilesystemDerivedStorage(photoStorage.directory);
  const reviewWorker =
    photoStorage.kind === "filesystem"
      ? new ReviewWorker(
          pool,
          new PhotoFiles(photoStorage.directory),
          new ReviewFiles(photoStorage.directory),
          processor,
        )
      : new S3ReviewWorker(
          pool,
          photos,
          new S3ReviewStorage(
            new S3Client({ region: photoStorage.region }),
            photoStorage.bucket,
          ),
          processor,
        );
  if (photoStorage.kind === "filesystem")
    await removeAbandonedAttempts(photoStorage.directory, new Date());
  console.log(JSON.stringify({ event: "stabilisation_worker_ready" }));
  let lastMetricsAt = 0;
  let stopping = false;
  let preferReview = true;
  for (const signal of ["SIGTERM", "SIGINT"])
    process.once(signal, () => {
      stopping = true;
    });
  try {
    while (!stopping) {
      try {
        if (Date.now() - lastMetricsAt >= metricsIntervalMilliseconds) {
          console.log(
            JSON.stringify({
              event: "stabilisation_progress",
              ...(await claims.metrics(new Date())),
            }),
          );
          lastMetricsAt = Date.now();
        }
        if (
          preferReview &&
          reviewWorker &&
          (await reviewWorker.processNext())
        ) {
          preferReview = false;
          continue;
        }
        const claim = await claims.claim(new Date());
        if (claim) {
          await processClaim(pool, claims, photos, derived, processor, claim);
          preferReview = true;
          continue;
        }
        if (!preferReview && reviewWorker && (await reviewWorker.processNext()))
          continue;
      } catch (error) {
        console.error(
          JSON.stringify({
            event: "stabilisation_worker_polling_failed",
            error: workerErrorDetails(error),
          }),
        );
      }
      await new Promise((done) => setTimeout(done, idlePollMilliseconds));
    }
  } finally {
    await pool.end();
  }
}

try {
  await main();
} catch (error) {
  console.error(
    JSON.stringify({
      event: "stabilisation_worker_stopped",
      error: workerErrorDetails(error),
    }),
  );
  process.exitCode = 1;
}
