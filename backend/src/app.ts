import { registerReports } from "./moderation/reports.js";
import { registerSpots } from "./spots/routes.js";
import {
  maxMetadataBytes,
  requestTimeoutMilliseconds,
} from "./spots/contract_limits.js";
import type { PhotoStorage } from "./spots/photo_storage.js";
import type { ReviewStorage } from "./reviews/review_storage.js";
import { createStorage } from "./storage/create_storage.js";
import { registerAccess } from "./access/access.js";
import Fastify, { type FastifyInstance } from "fastify";
import type { Pool } from "pg";
import type { Config } from "./config.js";
import { registerDiscovery } from "./projects/discovery.js";
import { registerStabilisationRoutes } from "./stabilisation/routes.js";
import { registerReviewRoutes } from "./reviews/routes.js";
import { registerPublicBrowserReads } from "./web/public_browser_reads.js";
import type { DerivedStorage } from "./stabilisation/derived_storage.js";
import {
  RekognitionPhotoModeration,
  type PhotoModeration,
} from "./moderation/photo_moderation.js";

export async function createApp(
  pool: Pool,
  config: Config,
  files?: PhotoStorage,
  reviews?: ReviewStorage,
  derived?: DerivedStorage,
  moderation?: PhotoModeration,
): Promise<FastifyInstance> {
  const storage = createStorage(config);
  const photos = files ?? storage.photos;
  const photoModeration =
    moderation ??
    (config.nudityCheck?.enabled && config.nudityCheck.region
      ? new RekognitionPhotoModeration(config.nudityCheck.region)
      : undefined);
  const app = Fastify({
    logger: false,
    bodyLimit: maxMetadataBytes,
    requestTimeout: requestTimeoutMilliseconds,
  });
  registerPublicBrowserReads(app);
  registerReports(app, pool, config);
  registerDiscovery(app, pool, config);
  registerAccess(app, pool, config);
  registerSpots(
    app,
    pool,
    config,
    photos,
    photoModeration,
    derived ?? storage.derived,
  );
  registerStabilisationRoutes(app, pool, config, derived ?? storage.derived);
  registerReviewRoutes(
    app,
    pool,
    config,
    photos,
    reviews ?? storage.reviews,
    derived ?? storage.derived,
    photoModeration,
  );
  await app.ready();
  return app;
}
