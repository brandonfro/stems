import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

// The page is built into ../docs, which GitHub Pages serves. The pictures already live there (the README shows them too),
// so the dev server serves that folder and the build leaves it alone.
export default defineConfig({
	base: "./",
	plugins: [react()],
	publicDir: "../docs",
	build: { outDir: "../docs", emptyOutDir: false, copyPublicDir: false },
});
