// Draws the picture the glass bends: soft patches of the stems' colors on the page's own color, with no shapes in it.
// Run `node backdrop.mjs` to write docs/backdrop.svg and docs/backdrop-dark.svg again.
import { writeFile } from "node:fs/promises";

// Tall, as the page is: the picture is laid over the whole page, not the window.
const W = 1600, H = 6400, PATCHES = 14;
// The app's track colors in order (MixerView.swift), as macOS draws them in light and in dark.
const colors = {
	light: ["#007aff", "#34c759", "#ff9500", "#af52de", "#ff3b30", "#30b0c7", "#ffcc00", "#ff2d55", "#5856d6", "#00c7be", "#32ade6", "#a2845e"],
	dark: ["#0a84ff", "#30d158", "#ff9f0a", "#bf5af2", "#ff453a", "#40c8e0", "#ffd60a", "#ff375f", "#5e5ce6", "#63e6e2", "#64d2ff", "#ac8e68"],
};
const page = { light: "#ffffff", dark: "#161617" };
// Faint, so that words can be read on it.
const strength = { light: 0.3, dark: 0.26 };

// The same numbers every run, so the picture doesn't change when it is drawn again.
let seed = 7;
const random = () => ((seed = (seed * 1664525 + 1013904223) >>> 0) / 2 ** 32);

// One patch after the other down the page, by turns towards the left and the right edge.
const patches = Array.from({ length: PATCHES }, (_, index) => ({
	x: Math.round(W * (index % 2 ? 0.78 + random() * 0.2 : 0.02 + random() * 0.2)),
	y: Math.round((H / PATCHES) * (index + 0.2 + random() * 0.6)),
	r: Math.round(620 + random() * 260),
	color: (index * 5) % 12,
}));

for (const mode of ["light", "dark"]) {
	const gradients = colors[mode].map((color, index) =>
		`<radialGradient id="c${index}"><stop offset="0" stop-color="${color}" stop-opacity="${strength[mode]}"/><stop offset=".5" stop-color="${color}" stop-opacity="${strength[mode] * 0.42}"/><stop offset="1" stop-color="${color}" stop-opacity="0"/></radialGradient>`).join("");
	const circles = patches.map((patch) => `<circle cx="${patch.x}" cy="${patch.y}" r="${patch.r}" fill="url(#c${patch.color})"/>`).join("");
	const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}"><defs>${gradients}</defs><rect width="${W}" height="${H}" fill="${page[mode]}"/>${circles}</svg>`;
	await writeFile(new URL(`../docs/backdrop${mode === "dark" ? "-dark" : ""}.svg`, import.meta.url), svg);
}
