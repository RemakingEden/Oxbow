import { fingerprint } from "../spots/manifest.js";
import { MaintenanceFailure } from "./project_inventory.js";

interface Service {
  environment?: Record<string, unknown>;
  volumes?: {
    type: string;
    source: string;
    target: string;
    read_only?: boolean;
  }[];
  networks?: Record<string, unknown>;
  image?: string;
}
interface Deployment {
  services: {
    api: Service;
    backup: Service;
    restore: Service;
    "stabilisation-worker": Service;
    database: Service;
  };
  volumes?: Record<string, { name?: string }>;
}
function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}
function isVolume(
  value: unknown,
): value is NonNullable<Service["volumes"]>[number] {
  return (
    isRecord(value) &&
    typeof value.type === "string" &&
    typeof value.source === "string" &&
    typeof value.target === "string" &&
    (value.read_only === undefined || typeof value.read_only === "boolean")
  );
}
function isService(value: unknown): value is Service {
  return (
    isRecord(value) &&
    (value.environment === undefined || isRecord(value.environment)) &&
    (value.volumes === undefined ||
      (Array.isArray(value.volumes) && value.volumes.every(isVolume))) &&
    (value.networks === undefined || isRecord(value.networks)) &&
    (value.image === undefined || typeof value.image === "string")
  );
}
function isDeployment(value: unknown): value is Deployment {
  if (!isRecord(value) || !isRecord(value.services)) return false;
  const services = value.services;
  if (
    !isService(services.api) ||
    !isService(services.backup) ||
    !isService(services.restore) ||
    !isService(services["stabilisation-worker"]) ||
    !isService(services.database)
  ) {
    return false;
  }
  if (value.volumes === undefined) return true;
  return (
    isRecord(value.volumes) &&
    Object.values(value.volumes).every(
      (volume) =>
        isRecord(volume) &&
        (volume.name === undefined || typeof volume.name === "string"),
    )
  );
}
export function verifyComposeContract(value: unknown) {
  if (!isDeployment(value))
    throw new MaintenanceFailure("Compose maintenance services are missing");
  const config = value;
  const services = config.services;
  const api = services.api,
    environment = api.environment ?? {},
    database = services.database.environment ?? {};
  let url: URL;
  try {
    url = new URL(String(environment.DATABASE_URL));
  } catch {
    throw new MaintenanceFailure("Compose database configuration is invalid");
  }
  if (
    url.hostname !== "database" ||
    (url.port && url.port !== "5432") ||
    url.pathname !== "/rewilding" ||
    decodeURIComponent(url.username) !== "rewilding" ||
    decodeURIComponent(url.password) !== database.POSTGRES_PASSWORD ||
    url.search ||
    url.hash ||
    database.POSTGRES_USER !== "rewilding" ||
    database.POSTGRES_DB !== "rewilding"
  )
    throw new MaintenanceFailure(
      "Maintenance requires the configured local rewilding PostgreSQL service",
    );
  if (
    !/^(?:docker\.io\/library\/)?postgres:16(?:[-.@]|$)/.test(
      services.database.image ?? "",
    )
  )
    throw new MaintenanceFailure(
      "Maintenance requires the PostgreSQL 16 service image",
    );
  if (environment.PHOTO_DIRECTORY !== "/app/data/photos")
    throw new MaintenanceFailure(
      "Maintenance requires the standard photo directory",
    );
  function mount(service: Service, readonly: boolean) {
    const mounts = service.volumes ?? [],
      photo = mounts.filter((mount) => mount.target === "/app/data/photos");
    if (
      photo.length !== 1 ||
      mounts.some((mount) => mount.target.startsWith("/app/data/photos/")) ||
      !!photo[0]!.read_only !== readonly
    )
      throw new MaintenanceFailure(
        "API and maintenance photo mounts must match; nested photo mounts are unsupported",
      );
    const selected = photo[0]!;
    if (!["volume", "bind"].includes(selected.type))
      throw new MaintenanceFailure("Unsupported photo mount type");
    return {
      type: selected.type,
      source:
        selected.type === "volume"
          ? (config.volumes?.[selected.source]?.name ?? selected.source)
          : selected.source,
    };
  }
  const expected = mount(api, false),
    keys = [
      "DATABASE_URL",
      "PHOTO_DIRECTORY",
      "ADMIN_SECRET",
      "PROJECT_NAME",
      "ALLOW_VISITOR_SPOT_CREATION",
      "MAP_TILE_URL",
      "MAP_ATTRIBUTION",
      "PORT",
      "STABILISATION_ENABLED",
      "STABILISATION_METHODS",
      "STABILISATION_DEFAULT",
    ];
  for (const [service, readonly] of [
    [services.backup, true],
    [services.restore, false],
  ] as const) {
    if (
      fingerprint(mount(service, readonly)) !== fingerprint(expected) ||
      keys.some((key) => service.environment?.[key] !== environment[key]) ||
      fingerprint(Object.keys(service.networks ?? {}).sort()) !==
        fingerprint(Object.keys(api.networks ?? {}).sort())
    )
      throw new MaintenanceFailure(
        "Compose overrides must give API, backup and restore matching storage, database, public configuration and networks",
      );
  }
  const worker = services["stabilisation-worker"];
  if (
    fingerprint(mount(worker, false)) !== fingerprint(expected) ||
    worker.environment?.DATABASE_URL !== environment.DATABASE_URL ||
    worker.environment?.PHOTO_DIRECTORY !== environment.PHOTO_DIRECTORY ||
    [
      "STABILISATION_ENABLED",
      "STABILISATION_METHODS",
      "STABILISATION_DEFAULT",
    ].some((key) => worker.environment?.[key] !== environment[key]) ||
    worker.environment?.ADMIN_SECRET !== undefined ||
    fingerprint(Object.keys(worker.networks ?? {}).sort()) !==
      fingerprint(Object.keys(api.networks ?? {}).sort())
  ) {
    throw new MaintenanceFailure(
      "Worker must share the API database, photo volume, stabilisation settings and networks without administrator credentials",
    );
  }
}
