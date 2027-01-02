import { type CSSProperties, useEffect, useRef, useState } from "react";
import { Button, Card, GlassProvider, Segment, SegmentedControl, TabBar, TabBarItem, Tooltip } from "refract-ui";

const GITHUB = "https://github.com/brandonfro/stems";
const INSTALL = ["brew trust brandonfro/tap", "brew install brandonfro/tap/stems"];

// What each option gives, from the engine's own list and the README's table of times.
const OPTIONS = [
	{ count: "4", model: "Demucs htdemucs", time: "About 6 seconds for each minute of the song", stems: ["Drums", "Bass", "Vocals", "Everything else"] },
	{ count: "6", model: "Demucs htdemucs_6s", time: "About 6 seconds for each minute of the song", stems: ["Drums", "Bass", "Vocals", "Guitar", "Piano", "Everything else"] },
	{
		count: "12", model: "DeFormer-S", time: "2 to 12 minutes for each minute of the song, by how fast your Mac is",
		stems: ["Drums", "Bass", "Vocals", "Piano", "Acoustic guitar", "Electric guitar", "Wind", "Pitched percussion", "Keys", "Sitar", "Effects", "Strings"],
	},
];

function StemPicker() {
	const [count, setCount] = useState("12");
	const option = OPTIONS.find((each) => each.count === count)!;
	return (
		<Card className="picker" heading={`${option.count} stems`} headingLevel={3} description={option.model}>
			<SegmentedControl label="How many stems" value={count} onValueChange={setCount}>
				{OPTIONS.map((each) => <Segment key={each.count} value={each.count}>{each.count}</Segment>)}
			</SegmentedControl>
			<ul className="stems">
				{option.stems.map((stem, index) => <li key={stem} style={{ "--stem": `var(--stem-${index + 1})` } as CSSProperties}>{stem}</li>)}
			</ul>
			<p className="time">{option.time}</p>
		</Card>
	);
}

const COPY_ICON = (
	<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
		<rect x="9" y="9" width="12" height="12" rx="2.5" />
		<path d="M5 15H4.5A2.5 2.5 0 0 1 2 12.500V4.500A2.500 2.500 0 0 1 4.500 2h8A2.500 2.500 0 0 1 15 4.500V5" />
	</svg>
);
const DONE_ICON = (
	<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="2.4" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
		<path d="M5 12.500l4.500 4.500L19 7.500" />
	</svg>
);

/** One command as a block of code with a copy button at its end, which shows a check for two seconds once it has copied. */
function Command({ children }: { children: string }) {
	const [copied, setCopied] = useState(false);
	const code = useRef<HTMLElement>(null);
	const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
	useEffect(() => () => clearTimeout(timer.current), []);

	async function copy() {
		try {
			await navigator.clipboard.writeText(children);
		} catch {
			// No clipboard here, as on a page not served over HTTPS: select the line, so Command-C copies it.
			const range = document.createRange();
			range.selectNodeContents(code.current!);
			getSelection()?.removeAllRanges();
			getSelection()?.addRange(range);
			return;
		}
		setCopied(true);
		clearTimeout(timer.current);
		timer.current = setTimeout(() => setCopied(false), 2000);
	}

	return (
		<Card className="command">
			<pre tabIndex={0}><code ref={code}>{children}</code></pre>
			<Tooltip content={copied ? "Copied" : "Copy"}>
				<Button className="copy" variant="plain" shape="circle" aria-label={`Copy ${children}`} data-copied={copied || undefined} onClick={copy}>
					{copied ? DONE_ICON : COPY_ICON}
				</Button>
			</Tooltip>
			<span className="said" role="status">{copied ? "Copied" : ""}</span>
		</Card>
	);
}

/** The two links that stay in the corner, on one piece of glass. Its pill slides to the link under the pointer or the keyboard, as the pill in the stem picker slides to the chosen count, and rests on Install while the install section is on screen. */
function Corner() {
	const [at, setAt] = useState<string | null>(null);
	const [under, setUnder] = useState<string | null>(null);
	useEffect(() => {
		const install = document.getElementById("install");
		if (!install) return;
		const watcher = new IntersectionObserver(([entry]) => setAt(entry.isIntersecting ? "install" : null), { rootMargin: "-40% 0px -40% 0px" });
		watcher.observe(install);
		return () => watcher.disconnect();
	}, []);
	return (
		<TabBar className="bar" label="Stems" value={under ?? at} onValueChange={(value) => { if (value === "install") setAt(value); }} onPointerLeave={() => setUnder(null)}>
			<TabBarItem value="install" icon={null} render={<a href="#install" />} onPointerEnter={() => setUnder("install")} onFocus={() => setUnder("install")} onBlur={() => setUnder(null)}>Install</TabBarItem>
			<TabBarItem value="github" icon={null} render={<a href={GITHUB} />} onPointerEnter={() => setUnder("github")} onFocus={() => setUnder("github")} onBlur={() => setUnder(null)}>GitHub</TabBarItem>
		</TabBar>
	);
}

export function App() {
	return (
		<GlassProvider>
			<Corner />

			<header className="sheet hero">
				<img className="icon" src="icon.png" width={512} height={512} alt="" />
				<h1>Stems</h1>
				<p className="line">Split any song into its instruments. <span>It runs locally on your Mac.</span></p>
				<div className="actions">
					<Button variant="prominent" size="large" render={<a href="#install" />}>Install with Homebrew</Button>
					<Button size="large" render={<a href={GITHUB} />}>Read the code on GitHub</Button>
				</div>
				<picture className="window">
					<source srcSet="mixer-dark.png" media="(prefers-color-scheme: dark)" />
					<img src="mixer.png" width={1600} height={1231} fetchPriority="high" alt="The Stems window: a song split into 12 stems, each on its own colored track with a fader, mute, solo and a MIDI button, and a loop set above them." />
				</picture>
			</header>

			<main>
				<section className="sheet">
					<h2 className="mid">4, 6 or 12 stems</h2>
					<p>Four or six take seconds. Twelve instrument families take minutes, and Stems tells you how long before you start.</p>
					<StemPicker />
					<picture className="window small"><img src="options.png" width={1600} height={924} loading="lazy" alt="The card shown before a split: a slider from quick to smooth, the model's name above it and the time it will take below." /></picture>
				</section>

				<section className="sheet">
					<h2 className="mid">Clean up what leaked through</h2>
					<p>EasyAudio is built in, with its ten presets. Switch between Cleaned, Original and Removed to hear what it took out.</p>
					<picture className="window"><img src="cleanup.png" width={1600} height={1231} loading="lazy" alt="The Clean Up panel beside four cleaned tracks, with a preset picker and a switch between Cleaned, Original and Removed." /></picture>
				</section>

				<section className="sheet">
					<h2 className="mid">Tempo and key, measured</h2>
					<p>Every song shows its tempo and key under its name. The drum stem sets the tempo to a hundredth of a beat per minute, and the pitched stems give the key. MIDI files and Live sets are written at that tempo.</p>
				</section>

				<section className="sheet">
					<h2 className="mid">Take the stems with you</h2>
					<div className="more">
						<Card heading="Any track as MIDI" headingLevel={3} description={<>The keys button on a track writes its notes as a <code>.mid</code> file, in time with the song.</>} />
						<Card heading="Straight into Logic or Live" headingLevel={3} description="Send every stem to its own track in Logic Pro or Ableton Live, bounce a mix, or drag a track to Finder." />
						<Card heading="Record what's playing" headingLevel={3} description="Capture whatever the Mac is playing and split that, with no driver to install." />
						<Card heading="Script it" headingLevel={3} description={<>The <code>stems</code> command does everything the window does.<code className="own">stems split song.wav --stems 12</code></>} />
					</div>
				</section>

				<section className="sheet install" id="install">
					<h2 className="mid">Install it with Homebrew</h2>
					<p>Homebrew builds Stems on your Mac and fetches each model from its maker. It takes several minutes and a few gigabytes.</p>
					<div className="brew">
						{INSTALL.map((line) => <Command key={line}>{line}</Command>)}
					</div>
					<p className="note">Stems needs Apple silicon, macOS 27 and Xcode. When it is done, <code>brew</code> says how to put the app in Applications and add MIDI. You can also <a href={`${GITHUB}#installing`}>build it by hand</a>.</p>
				</section>

				<section className="sheet">
					<h2 className="mid">Open source</h2>
					<p>All of Stems' code is on GitHub under AGPL-3.0, for you to read, change and build. The models keep their makers' licenses: Demucs is MIT, and DeFormer and MuScriptor are free for non-commercial use.</p>
					<div className="actions">
						<Button render={<a href={GITHUB} />}>Read the code on GitHub</Button>
					</div>
				</section>
			</main>

			<footer>
				<span>Stems</span>
				<a href={GITHUB}>GitHub</a>
				<a href={`${GITHUB}#license`}>License</a>
			</footer>
		</GlassProvider>
	);
}
