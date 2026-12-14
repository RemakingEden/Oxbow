export const maxDerivedImageBytes = 96 * 1024 * 1024;
export const maxDerivedImagePixels = 20_000_000;

const pngSignature = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);

export function hasValidDerivedImageHeader(bytes: Buffer): boolean {
  if (
    bytes.length < 33 ||
    !bytes.subarray(0, 8).equals(pngSignature) ||
    bytes.toString("ascii", 12, 16) !== "IHDR" ||
    bytes[24] !== 8 ||
    bytes[25] !== 6
  ) {
    return false;
  }
  const width = bytes.readUInt32BE(16);
  const height = bytes.readUInt32BE(20);
  return width > 0 && height > 0 && width * height <= maxDerivedImagePixels;
}
