// Builds the page into ../docs: the scripts and styles, then the page itself rendered to HTML,
// so it reads and looks finished before any JavaScript runs.
import { copyFile, readFile, rm, writeFile } from "node:fs/promises";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "vite";

const here = (path) => fileURLToPath(new URL(path, import.meta.url));

await rm(here("../docs/assets"), { recursive: true, force: true });
await build();
await build({ build: { ssr: "src/entry-server.tsx", outDir: here(".server"), emptyOutDir: true }, logLevel: "warn" });

const { render } = await import(pathToFileURL(here(".server/entry-server.js")).href);
const page = here("../docs/index.html");
const html = await readFile(page, "utf8");
if (!html.includes("<!--app-->")) throw new Error("index.html has no <!--app--> to fill");
await writeFile(page, html.replace("<!--app-->", render()));
// Refract UI's code is in the script, so its license goes with it.
await copyFile(here("node_modules/refract-ui/LICENSE"), here("../docs/assets/refract-ui-LICENSE.txt"));
await rm(here(".server"), { recursive: true, force: true });
console.log("Wrote docs/index.html");
