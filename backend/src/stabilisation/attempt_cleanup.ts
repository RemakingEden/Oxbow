import { readdir, lstat, unlink } from "node:fs/promises";
import { join } from "node:path";

const abandonedAfterMilliseconds = 10 * 60_000;
const maximumEntries = 250_000;
const maximumDepth = 6;

export async function removeAbandonedAttempts(
  photoDirectory: string,
  now: Date,
): Promise<number> {
  const root = join(photoDirectory, "stabilised");
  let visited = 0;
  let removed = 0;
  async function visit(directory: string, depth: number): Promise<void> {
    if (depth > maximumDepth) throw new Error("Derived photo tree is too deep");
    for (const entry of await readdir(directory, { withFileTypes: true })) {
      visited++;
      if (visited > maximumEntries)
        throw new Error("Derived photo tree exceeds limits");
      const path = join(directory, entry.name);
      if (entry.isDirectory()) {
        await visit(path, depth + 1);
      } else if (
        entry.isFile() &&
        /^[a-f0-9-]{36}\.png\.part$/.test(entry.name)
      ) {
        const details = await lstat(path);
        if (
          details.isFile() &&
          now.getTime() - details.mtimeMs > abandonedAfterMilliseconds
        ) {
          await unlink(path);
          removed++;
        }
      } else if (entry.isSymbolicLink()) {
        throw new Error("Derived photo tree contains a symbolic link");
      }
    }
  }
  await visit(root, 0);
  return removed;
}
