import { resolve } from "node:path";
import { readUploadLimits, type UploadLimits } from "./limits/upload_quota.js";
import { isAdministratorSecret } from "./access/administrator_secret_format.js";

export const stabilisationMethods = [
  "sift_similarity",
  "ecc_rigid",
  "sift_perspective",
] as const;
export type StabilisationMethod = (typeof stabilisationMethods)[number];

export interface Config {
  databaseUrl: string;
  databaseTimeoutMilliseconds: number;
  photoDirectory: string;
  photoStorage:
    | { kind: "filesystem"; directory: string }
    | { kind: "s3"; bucket: string; region: string };
  adminSecret: string;
  name: string;
  allowVisitorSpotCreation: boolean;
  map: { tileUrl: string; attribution: string };
  port: number;
  uploadLimits: UploadLimits;
  spotMinPublicationIntervalSeconds: number;
  spotRemovalDays: number;
  displayImage: { compression: boolean; maxEdge: number; quality: number };
  uploadImage: { maxEdge: number; quality: number } | null;
  uploadImageMaxBytes: number | null;
  nudityCheck?: { enabled: boolean; region: string | null };
  stabilisation: {
    enabled: boolean;
    methods: readonly StabilisationMethod[];
    defaultMethod: StabilisationMethod | "original";
    showOnlyReadyDefault: boolean;
  };
}

export function readStabilisation(
  env: NodeJS.ProcessEnv,
): Config["stabilisation"] {
  const enabledValue = env.STABILISATION_ENABLED ?? "false";
  if (enabledValue !== "true" && enabledValue !== "false") {
    throw new Error("STABILISATION_ENABLED must be true or false");
  }
  const methodNames = (env.STABILISATION_METHODS ?? "sift_similarity")
    .split(",")
    .map((name) => name.trim());
  const allowedMethods: readonly string[] = stabilisationMethods;
  if (
    methodNames.some((name) => !allowedMethods.includes(name)) ||
    new Set(methodNames).size !== methodNames.length ||
    (enabledValue === "true" && methodNames.length === 0)
  ) {
    throw new Error(
      "STABILISATION_METHODS must list distinct supported methods",
    );
  }
  const defaultMethod = env.STABILISATION_DEFAULT ?? "original";
  if (
    defaultMethod !== "original" &&
    (enabledValue !== "true" || !methodNames.includes(defaultMethod))
  ) {
    throw new Error(
      "STABILISATION_DEFAULT must be original or an enabled method",
    );
  }
  const onlyDefault = env.STABILISATION_ONLY_DEFAULT ?? "false";
  if (onlyDefault !== "true" && onlyDefault !== "false") {
    throw new Error("STABILISATION_ONLY_DEFAULT must be true or false");
  }
  if (
    onlyDefault === "true" &&
    (enabledValue !== "true" || defaultMethod === "original")
  ) {
    throw new Error(
      "STABILISATION_ONLY_DEFAULT requires an enabled stabilisation method as default",
    );
  }
  return {
    enabled: enabledValue === "true",
    methods: methodNames as StabilisationMethod[],
    defaultMethod: defaultMethod as StabilisationMethod | "original",
    showOnlyReadyDefault: onlyDefault === "true",
  };
}

export function readPhotoStorage(
  env: NodeJS.ProcessEnv,
): Config["photoStorage"] {
  const photoDirectory = resolve(env.PHOTO_DIRECTORY ?? "data/photos");
  const storageKind = env.PHOTO_STORAGE ?? "filesystem";
  if (storageKind !== "filesystem" && storageKind !== "s3") {
    throw new Error("PHOTO_STORAGE must be filesystem or s3");
  }
  return storageKind === "filesystem"
    ? { kind: "filesystem", directory: photoDirectory }
    : readS3Storage(env);
}

export function readConfig(env: NodeJS.ProcessEnv): Config {
  const databaseUrl = readDatabaseUrl(env);
  const databaseTimeoutMilliseconds = Number(env.DATABASE_TIMEOUT_MS ?? "5000");
  if (
    !Number.isInteger(databaseTimeoutMilliseconds) ||
    databaseTimeoutMilliseconds < 1 ||
    databaseTimeoutMilliseconds > 60_000
  ) {
    throw new Error("DATABASE_TIMEOUT_MS must be between 1 and 60000");
  }
  const photoDirectory = resolve(env.PHOTO_DIRECTORY ?? "data/photos");
  const photoStorage = readPhotoStorage(env);
  const adminSecret =
    env.ADMIN_PASSWORD_MIN_8_CHARACTERS_CHOOSE_STRONG_PASSWORD ??
    env.ADMIN_PASSWORD ??
    env.ADMIN_PASSPHRASE_4_PLUS_RANDOM_LOWERCASE_WORDS_SINGLE_SPACES ??
    env.ADMIN_SECRET;
  if (!adminSecret || !isAdministratorSecret(adminSecret)) {
    throw new Error(
      "Administrator password must contain at least 8 characters",
    );
  }
  const name = (env.PROJECT_NAME ?? "Oxbow Project").trim();
  const attribution = (
    env.MAP_ATTRIBUTION ?? "© OpenStreetMap contributors"
  ).trim();
  const tileUrl =
    env.MAP_TILE_URL ?? "https://tile.openstreetmap.org/{z}/{x}/{y}.png";
  const tiles = new URL(tileUrl);
  if (!name || name.length > 200 || !attribution || attribution.length > 1000) {
    throw new Error(
      "Project name and map attribution must be nonempty and within length limits",
    );
  }
  if (
    tiles.protocol !== "https:" ||
    tiles.username ||
    tiles.password ||
    !["{z}", "{x}", "{y}"].every((part) => tileUrl.includes(part))
  ) {
    throw new Error(
      "MAP_TILE_URL must be an HTTPS tile template without credentials",
    );
  }
  const policy = env.ALLOW_VISITOR_SPOT_CREATION ?? "false";
  if (!["true", "false"].includes(policy))
    throw new Error("ALLOW_VISITOR_SPOT_CREATION must be true or false");
  const port = Number(env.PORT ?? "3000");
  if (!Number.isInteger(port) || port < 1 || port > 65535)
    throw new Error("PORT must be between 1 and 65535");
  const stabilisation = readStabilisation(env);
  const nudityCheckEnabled = env.NUDITY_CHECK_ENABLED ?? "false";
  if (nudityCheckEnabled !== "true" && nudityCheckEnabled !== "false")
    throw new Error("NUDITY_CHECK_ENABLED must be true or false");
  if (nudityCheckEnabled === "true" && !env.AWS_REGION)
    throw new Error("AWS_REGION is required when NUDITY_CHECK_ENABLED is true");
  const spotMinPublicationIntervalSeconds = Number(
    env.SPOT_MIN_PUBLICATION_INTERVAL_SECONDS ?? "3600",
  );
  if (
    !Number.isSafeInteger(spotMinPublicationIntervalSeconds) ||
    spotMinPublicationIntervalSeconds < 0 ||
    spotMinPublicationIntervalSeconds > 604800
  ) {
    throw new Error(
      "SPOT_MIN_PUBLICATION_INTERVAL_SECONDS must be between 0 and 604800",
    );
  }
  const spotRemovalDays = Number(env.SPOT_REMOVAL_DAYS ?? "30");
  if (
    !Number.isSafeInteger(spotRemovalDays) ||
    spotRemovalDays < 1 ||
    spotRemovalDays > 3650
  )
    throw new Error("SPOT_REMOVAL_DAYS must be between 1 and 3650");
  return {
    databaseUrl,
    databaseTimeoutMilliseconds,
    photoDirectory,
    photoStorage,
    adminSecret,
    name,
    allowVisitorSpotCreation: policy === "true",
    map: { tileUrl, attribution },
    port,
    uploadLimits: readUploadLimits(env),
    spotMinPublicationIntervalSeconds,
    spotRemovalDays,
    displayImage: readDisplayImage(env),
    uploadImage: readUploadImage(env),
    uploadImageMaxBytes: readUploadImageMaxBytes(env),
    nudityCheck: {
      enabled: nudityCheckEnabled === "true",
      region: env.AWS_REGION ?? null,
    },
    stabilisation,
  };
}

function readUploadImage(env: NodeJS.ProcessEnv): Config["uploadImage"] {
  const enabled = env.UPLOAD_IMAGE_COMPRESSION ?? "false";
  if (enabled !== "true" && enabled !== "false")
    throw new Error("UPLOAD_IMAGE_COMPRESSION must be true or false");
  const maxEdge = Number(env.UPLOAD_IMAGE_MAX_EDGE ?? "2560");
  const quality = Number(env.UPLOAD_IMAGE_QUALITY ?? "85");
  if (!Number.isInteger(maxEdge) || maxEdge < 320 || maxEdge > 4096)
    throw new Error("UPLOAD_IMAGE_MAX_EDGE must be between 320 and 4096");
  if (!Number.isInteger(quality) || quality < 40 || quality > 95)
    throw new Error("UPLOAD_IMAGE_QUALITY must be between 40 and 95");
  return enabled === "true" ? { maxEdge, quality } : null;
}

function readUploadImageMaxBytes(env: NodeJS.ProcessEnv): number | null {
  if ((env.UPLOAD_IMAGE_COMPRESSION ?? "false") !== "true") return null;
  const maxBytes = Number(env.UPLOAD_IMAGE_MAX_BYTES ?? 8 * 1024 * 1024);
  if (
    !Number.isSafeInteger(maxBytes) ||
    maxBytes < 1 ||
    maxBytes > 25 * 1024 * 1024
  )
    throw new Error("UPLOAD_IMAGE_MAX_BYTES must be between 1 and 26214400");
  return maxBytes;
}

function readDisplayImage(env: NodeJS.ProcessEnv): Config["displayImage"] {
  const compression = env.DISPLAY_IMAGE_COMPRESSION ?? "false";
  if (compression !== "true" && compression !== "false")
    throw new Error("DISPLAY_IMAGE_COMPRESSION must be true or false");
  const maxEdge = Number(env.DISPLAY_IMAGE_MAX_EDGE ?? "1600");
  const quality = Number(env.DISPLAY_IMAGE_QUALITY ?? "80");
  if (!Number.isInteger(maxEdge) || maxEdge < 320 || maxEdge > 4096)
    throw new Error("DISPLAY_IMAGE_MAX_EDGE must be between 320 and 4096");
  if (!Number.isInteger(quality) || quality < 40 || quality > 95)
    throw new Error("DISPLAY_IMAGE_QUALITY must be between 40 and 95");
  return { compression: compression === "true", maxEdge, quality };
}

function readS3Storage(
  env: NodeJS.ProcessEnv,
): Extract<Config["photoStorage"], { kind: "s3" }> {
  const bucket = env.S3_BUCKET;
  const region = env.AWS_REGION;
  if (!bucket || !/^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$/.test(bucket)) {
    throw new Error("S3_BUCKET must be a valid S3 bucket name");
  }
  if (!region || !/^[a-z]{2}(?:-gov)?-[a-z]+-\d+$/.test(region)) {
    throw new Error("AWS_REGION must be a valid AWS region");
  }
  return { kind: "s3", bucket, region };
}

export function readDatabaseUrl(env: NodeJS.ProcessEnv): string {
  const databaseUrl = env.DATABASE_URL ?? cloudDatabaseUrl(env);
  if (
    !databaseUrl ||
    !["postgres:", "postgresql:"].includes(new URL(databaseUrl).protocol)
  ) {
    throw new Error("DATABASE_URL must be a PostgreSQL URL");
  }
  return databaseUrl;
}

function cloudDatabaseUrl(env: NodeJS.ProcessEnv): string | undefined {
  if (!env.DATABASE_CREDENTIALS) return undefined;
  let credentials: unknown;
  try {
    credentials = JSON.parse(env.DATABASE_CREDENTIALS);
  } catch {
    throw new Error("DATABASE_CREDENTIALS must be a JSON object");
  }
  if (
    !credentials ||
    typeof credentials !== "object" ||
    Array.isArray(credentials)
  )
    throw new Error("DATABASE_CREDENTIALS must be a JSON object");
  const values = credentials as Record<string, unknown>;
  if (
    typeof values.username !== "string" ||
    !values.username ||
    typeof values.password !== "string" ||
    !values.password ||
    !env.DB_HOST ||
    !/^[a-zA-Z0-9.-]+$/.test(env.DB_HOST) ||
    !env.DB_NAME ||
    !/^[a-zA-Z][a-zA-Z0-9_]*$/.test(env.DB_NAME)
  )
    throw new Error("Cloud database settings are incomplete");
  const url = new URL(`postgresql://${env.DB_HOST}:5432/${env.DB_NAME}`);
  url.username = values.username;
  url.password = values.password;
  url.searchParams.set("sslmode", "verify-full");
  return url.toString();
}
