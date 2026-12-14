import { createHash } from "node:crypto";
import {
  maxFirstCaptureAccuracyMetres,
  maxImageBytes,
  maxSpotNameLength,
  maxSpotDescriptionLength,
} from "./contract_limits.js";

const maxCameraNameLength = 200;
const maxLocationAgeMicroseconds = 30_000_000n;
const maxLocationFutureMicroseconds = 5_000_000n;
export class StorageFailure extends Error {
  constructor(
    public readonly statusCode: number,
    message: string,
  ) {
    super(message);
  }
}
export interface ImageFacts {
  checksum: string;
  length: number;
  mediaType: string;
}
export interface Manifest {
  observationId: string;
  name: string;
  descriptionMarkdown?: string;
  capturedAt: string;
  timezoneOffsetMinutes: number;
  position: {
    latitude: number;
    longitude: number;
    accuracy: number;
    measuredAt: string;
  } | null;
  referenceObservationId?: string;
  spotPosition?: { latitude: number; longitude: number };
  spotPositionSelection?: "accurateGps" | "userConfirmed";
  spotGps?: {
    latitude: number;
    longitude: number;
    accuracy: number;
    measuredAt: string;
  };
  locationStatus?: "available" | "unavailable";
  settings: {
    cameraName: string;
    lensDirection: string;
    zoom: number;
    orientation: string;
    orientationSource?: string;
  };
  heading: number | null;
  tilt: number | null;
  sensorStatus: string;
  image: ImageFacts;
}
function invalid(): never {
  throw new StorageFailure(400, "Invalid capture metadata");
}
export function validId(value: string): boolean {
  return /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/.test(
    value,
  );
}
function object(
  value: unknown,
  requiredKeys: string[],
  optionalKeys: string[] = [],
): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value))
    return invalid();
  const result = value as Record<string, unknown>;
  if (
    requiredKeys.some((key) => !(key in result)) ||
    Object.keys(result).some(
      (key) => !requiredKeys.includes(key) && !optionalKeys.includes(key),
    )
  )
    return invalid();
  return result;
}
function number(
  value: unknown,
  minimum: number,
  maximum: number,
): value is number {
  return (
    typeof value === "number" &&
    Number.isFinite(value) &&
    value >= minimum &&
    value <= maximum
  );
}
function text(value: unknown, maxLength: number): value is string {
  return (
    typeof value === "string" &&
    value.trim().length > 0 &&
    value.length <= maxLength
  );
}
function timestamp(value: unknown): bigint {
  if (
    typeof value !== "string" ||
    !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z$/.test(value)
  )
    return invalid();
  const date = new Date(value);
  if (
    !Number.isFinite(date.valueOf()) ||
    date.toISOString().slice(0, 19) !== value.slice(0, 19)
  )
    return invalid();
  return (
    BigInt(date.valueOf()) * 1000n +
    BigInt((value.split(".")[1]?.slice(0, -1) ?? "").padEnd(6, "0").slice(3))
  );
}
export function parseManifest(
  value: unknown,
  { repeat = false }: { repeat?: boolean } = {},
): Manifest {
  const manifest = object(
    value,
    [
      "observationId",
      "name",
      "capturedAt",
      "timezoneOffsetMinutes",
      "position",
      "settings",
      "heading",
      "tilt",
      "sensorStatus",
      "image",
      ...(repeat
        ? ["referenceObservationId", "spotPosition", "locationStatus"]
        : []),
    ],
    repeat
      ? []
      : [
          "spotPosition",
          "spotPositionSelection",
          "spotGps",
          "descriptionMarkdown",
        ],
  );
  if (
    typeof manifest.observationId !== "string" ||
    !validId(manifest.observationId) ||
    !text(manifest.name, maxSpotNameLength) ||
    manifest.name !== manifest.name.trim() ||
    !number(manifest.timezoneOffsetMinutes, -840, 840) ||
    !Number.isInteger(manifest.timezoneOffsetMinutes)
  )
    return invalid();
  if (
    manifest.descriptionMarkdown !== undefined &&
    (typeof manifest.descriptionMarkdown !== "string" ||
      manifest.descriptionMarkdown.length > maxSpotDescriptionLength)
  )
    return invalid();
  const capturedAtMicroseconds = timestamp(manifest.capturedAt);
  const hasChosenSpotPosition =
    !repeat &&
    ("spotPosition" in manifest ||
      "spotPositionSelection" in manifest ||
      "spotGps" in manifest);
  if (hasChosenSpotPosition) {
    const chosen = object(manifest.spotPosition, ["latitude", "longitude"]);
    if (
      !number(chosen.latitude, -90, 90) ||
      !number(chosen.longitude, -180, 180) ||
      !["userConfirmed", "accurateGps"].includes(
        manifest.spotPositionSelection as string,
      )
    )
      return invalid();
    if (manifest.spotPositionSelection === "accurateGps") {
      const gps = object(manifest.spotGps, [
        "latitude",
        "longitude",
        "accuracy",
        "measuredAt",
      ]);
      if (
        !number(gps.latitude, -90, 90) ||
        !number(gps.longitude, -180, 180) ||
        !number(gps.accuracy, 0, maxFirstCaptureAccuracyMetres) ||
        gps.latitude !== chosen.latitude ||
        gps.longitude !== chosen.longitude ||
        timestamp(gps.measuredAt) <
          capturedAtMicroseconds - maxLocationAgeMicroseconds
      )
        return invalid();
    } else if ("spotGps" in manifest) return invalid();
  }
  if (repeat) {
    const spotPosition = object(manifest.spotPosition, [
      "latitude",
      "longitude",
    ]);
    if (
      typeof manifest.referenceObservationId !== "string" ||
      !validId(manifest.referenceObservationId) ||
      !number(spotPosition.latitude, -90, 90) ||
      !number(spotPosition.longitude, -180, 180) ||
      !["available", "unavailable"].includes(
        manifest.locationStatus as string,
      ) ||
      (manifest.locationStatus === "unavailable") !==
        (manifest.position === null)
    )
      return invalid();
  }
  if ((!repeat && !hasChosenSpotPosition) || manifest.position !== null) {
    const position = object(manifest.position, [
      "latitude",
      "longitude",
      "accuracy",
      "measuredAt",
    ]);
    const locationAgeMicroseconds =
      capturedAtMicroseconds - timestamp(position.measuredAt);
    if (
      !number(position.latitude, -90, 90) ||
      !number(position.longitude, -180, 180) ||
      !number(
        position.accuracy,
        0,
        repeat || hasChosenSpotPosition
          ? Number.MAX_VALUE
          : maxFirstCaptureAccuracyMetres,
      ) ||
      locationAgeMicroseconds < -maxLocationFutureMicroseconds ||
      locationAgeMicroseconds > maxLocationAgeMicroseconds
    )
      return invalid();
  }
  const settings = object(
    manifest.settings,
    ["cameraName", "lensDirection", "zoom", "orientation"],
    ["orientationSource"],
  );
  if (
    !text(settings.cameraName, maxCameraNameLength) ||
    settings.lensDirection !== "back" ||
    settings.zoom !== 1 ||
    !["portraitUp", "portraitDown", "landscapeLeft", "landscapeRight"].includes(
      settings.orientation as string,
    ) ||
    (settings.orientationSource !== undefined &&
      !["sensor", "cameraUi"].includes(settings.orientationSource as string))
  )
    return invalid();
  if (
    (manifest.heading !== null && !number(manifest.heading, 0, 359.999999)) ||
    (manifest.tilt !== null && !number(manifest.tilt, -180, 180)) ||
    !["not_collected_in_this_story", "unavailable", "available"].includes(
      manifest.sensorStatus as string,
    ) ||
    (manifest.sensorStatus !== "available" &&
      (manifest.heading !== null || manifest.tilt !== null))
  )
    return invalid();
  const image = object(manifest.image, ["checksum", "length", "mediaType"]);
  if (
    typeof image.checksum !== "string" ||
    !/^[a-f0-9]{64}$/.test(image.checksum) ||
    !number(image.length, 5, maxImageBytes) ||
    !Number.isInteger(image.length) ||
    image.mediaType !== "image/jpeg"
  )
    return invalid();
  return manifest as unknown as Manifest;
}

export function baselineSpotPosition(metadata: Manifest): {
  latitude: number;
  longitude: number;
} {
  const position = metadata.spotPosition ?? metadata.position;
  if (position === null || position === undefined) return invalid();
  return { latitude: position.latitude, longitude: position.longitude };
}
export function fingerprint(value: unknown): string {
  const canonical = (entry: unknown): unknown =>
    Array.isArray(entry)
      ? entry.map(canonical)
      : entry && typeof entry === "object"
        ? Object.fromEntries(
            Object.entries(entry)
              .sort(([firstKey], [secondKey]) =>
                firstKey.localeCompare(secondKey),
              )
              .map(([key, item]) => [key, canonical(item)]),
          )
        : entry;
  return createHash("sha256")
    .update(JSON.stringify(canonical(value)))
    .digest("hex");
}
export function verifyBytes(bytes: Buffer, image: ImageFacts): void {
  if (bytes.length > maxImageBytes)
    throw new StorageFailure(413, "Photograph exceeds 25 MiB");
  if (
    bytes.length !== image.length ||
    createHash("sha256").update(bytes).digest("hex") !== image.checksum ||
    bytes[0] !== 255 ||
    bytes[1] !== 216 ||
    bytes[2] !== 255 ||
    bytes.at(-2) !== 255 ||
    bytes.at(-1) !== 217
  )
    throw new StorageFailure(
      422,
      "Photograph does not match its metadata or JPEG container",
    );
}
