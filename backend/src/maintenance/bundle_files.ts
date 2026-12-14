import { constants } from "node:fs";
import { createHash } from "node:crypto";
import { open, lstat, mkdir, readdir, chown, chmod } from "node:fs/promises";
import { dirname, join } from "node:path";
import { MaintenanceFailure } from "./project_inventory.js";

export interface BundleFile {
  path: string;
  length: number;
  checksum: string;
}
export interface FileTree {
  directories: string[];
  files: BundleFile[];
}
export function safePath(path: string): boolean {
  return (
    typeof path === "string" &&
    path.length > 0 &&
    path.length <= 4096 &&
    !path.includes("\\") &&
    !path.includes("\0") &&
    path
      .split("/")
      .every((segment) => segment !== "" && segment !== "." && segment !== "..")
  );
}
export async function syncDirectory(path: string) {
  const dir = await open(path, "r");
  try {
    await dir.sync();
  } finally {
    await dir.close();
  }
}
export async function inspectFile(
  root: string,
  path: string,
): Promise<BundleFile> {
  if (!safePath(path)) throw new MaintenanceFailure("Unsafe backup path");
  const file = await open(
    join(root, path),
    constants.O_RDONLY | constants.O_NOFOLLOW,
  );
  try {
    const stat = await file.stat();
    if (!stat.isFile())
      throw new MaintenanceFailure("Backup contains a non-regular file");
    const hash = createHash("sha256");
    let length = 0;
    for await (const chunk of file.createReadStream({ autoClose: false })) {
      hash.update(chunk);
      length += chunk.length;
    }
    if (length !== stat.size || (await file.stat()).size !== length)
      throw new MaintenanceFailure("File changed during verification");
    return { path, length, checksum: hash.digest("hex") };
  } finally {
    await file.close();
  }
}
export async function readTree(
  root: string,
  excluded = new Set<string>(),
): Promise<FileTree> {
  const stat = await lstat(root);
  if (!stat.isDirectory() || stat.isSymbolicLink())
    throw new MaintenanceFailure("Backup root must be a real directory");
  const directories: string[] = [],
    files: BundleFile[] = [];
  async function walk(relative: string, depth: number): Promise<void> {
    if (depth > 64) throw new MaintenanceFailure("Photo tree is too deep");
    for (const name of (await readdir(join(root, relative))).sort()) {
      const path = relative ? relative + "/" + name : name;
      if (excluded.has(path)) continue;
      if (!safePath(path)) throw new MaintenanceFailure("Unsafe photo path");
      const item = await lstat(join(root, path));
      if (item.isSymbolicLink())
        throw new MaintenanceFailure(
          "Symlinks are not supported in photo backups",
        );
      if (item.isDirectory()) {
        directories.push(path);
        await walk(path, depth + 1);
      } else if (item.isFile()) files.push(await inspectFile(root, path));
      else
        throw new MaintenanceFailure(
          "Special files are not supported in photo backups",
        );
    }
  }
  await walk("", 0);
  return {
    directories: directories.sort(),
    files: files.sort((a, b) => a.path.localeCompare(b.path)),
  };
}
export async function copyTree(
  source: string,
  target: string,
  tree: FileTree,
  owner?: { uid: number; gid: number },
) {
  for (const path of tree.directories) {
    await mkdir(join(target, path), { mode: 0o700 });
    if (owner) {
      await chown(join(target, path), owner.uid, owner.gid);
      if (path === "stabilised" || path.startsWith("stabilised/"))
        await chmod(join(target, path), 0o770);
      else if (path === "originals") await chmod(join(target, path), 0o750);
    }
  }
  for (const entry of tree.files) {
    const input = await open(
      join(source, entry.path),
      constants.O_RDONLY | constants.O_NOFOLLOW,
    );
    try {
      const output = await open(join(target, entry.path), "wx", 0o600);
      try {
        for await (const chunk of input.createReadStream({ autoClose: false }))
          await output.writeFile(chunk);
        if (owner) await output.chown(owner.uid, owner.gid);
        if (
          owner &&
          (entry.path.startsWith("originals/") ||
            entry.path.startsWith("stabilised/"))
        )
          await output.chmod(0o640);
        await output.sync();
      } finally {
        await output.close();
      }
    } finally {
      await input.close();
    }
    const actual = await inspectFile(target, entry.path);
    if (actual.length !== entry.length || actual.checksum !== entry.checksum)
      throw new MaintenanceFailure("Copied photo does not match the snapshot");
    await syncDirectory(dirname(join(target, entry.path)));
  }
  for (const path of [...tree.directories].reverse())
    await syncDirectory(join(target, path));
  await syncDirectory(target);
}
