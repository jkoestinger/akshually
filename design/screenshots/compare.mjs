// Compares two sets of screenshots taken by capture.mjs, pixel for pixel (see README.md beside
// this file):
//
//     node compare.mjs <before> <after>               every shot of both sets
//     node compare.mjs <before> <after> --diff <dir>  the diff images into <dir>, not <after>-diff
//
// A shot differs when it is in one set only, when its size changed, or when a pixel changed. For
// a changed pixel it prints how many and the box they are in, and saves the after shot with the
// changed pixels in red. It exits 1 when a shot differs. Needs ImageMagick (`magick`).

import { spawnSync } from "node:child_process"
import { existsSync } from "node:fs"
import { mkdir, readdir, readFile, rm } from "node:fs/promises"
import { join, resolve } from "node:path"

const args = process.argv.slice(2)
const dirs = []
let diffDir
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--diff") diffDir = resolve(args[++i])
  else dirs.push(resolve(args[i]))
}
if (dirs.length !== 2) {
  console.error("usage: node compare.mjs <before> <after> [--diff <dir>]")
  process.exit(2)
}
const [before, after] = dirs
diffDir ??= after + "-diff"

// The shots of a set, as "dark/00-no-session.png".
const shotsOf = async (dir) => {
  const names = []
  for (const theme of ["dark", "light"]) {
    if (!existsSync(join(dir, theme))) continue
    for (const file of await readdir(join(dir, theme))) if (file.endsWith(".png")) names.push(`${theme}/${file}`)
  }
  return names
}

const magick = (...args) => {
  const result = spawnSync("magick", args, { encoding: "utf8" })
  if (result.error) throw new Error(`magick can't be run: ${result.error.message}`)
  return result
}
const size = (path) => magick("identify", "-format", "%wx%h", path).stdout.trim()

const inBefore = new Set(await shotsOf(before))
const inAfter = new Set(await shotsOf(after))
const names = [...new Set([...inBefore, ...inAfter])].sort()
if (names.length === 0) {
  console.error(`no shots in ${before} or ${after}`)
  process.exit(2)
}

await rm(diffDir, { recursive: true, force: true })
const differences = []
for (const name of names) {
  if (!inAfter.has(name)) differences.push(`${name}: only in before`)
  else if (!inBefore.has(name)) differences.push(`${name}: only in after`)
  else {
    const [a, b] = [join(before, name), join(after, name)]
    // The same pixels are the same file: both sets come out of the same encoder.
    if ((await readFile(a)).equals(await readFile(b))) continue
    if (size(a) !== size(b)) differences.push(`${name}: ${size(a)} before, ${size(b)} after`)
    else {
      const diff = join(diffDir, name)
      await mkdir(join(diff, ".."), { recursive: true })
      // The after shot, faded, with the changed pixels in red.
      magick("compare", a, b, diff)
      // White where any channel changed: how many pixels, and the box around them.
      const changed = ["-alpha", "off", "-compose", "difference", "-composite", "-separate", "-evaluate-sequence", "Max", "-threshold", "0"]
      const [pixels, box] = magick(a, b, ...changed, "-format", "%[fx:round(mean*w*h)] %@", "info:").stdout.trim().split(" ")
      differences.push(`${name}: ${pixels} pixels differ, in ${box}, see ${diff}`)
    }
  }
}

if (differences.length === 0) console.log(`${names.length} shots, all the same`)
else {
  console.error(differences.join("\n"))
  console.error(`\n${differences.length} of ${names.length} shots differ`)
  process.exit(1)
}
