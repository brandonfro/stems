import { type CSSProperties, useEffect, useRef, useState } from "react";
import { Accordion, AccordionItem, Button, Card, GlassProvider, Segment, SegmentedControl, Tooltip } from "refract-ui";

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

// What the app does, one at a time: the words on one side and what it looks like on the other.
const FEATURES = [
	{ id: "split", heading: "Split into 4, 6 or 12 stems", text: "Four or six take seconds. Twelve instrument families take minutes, and Stems tells you how long before you start.", show: "options" },
	{ id: "mix", heading: "Play, solo and loop", text: "Every stem is on its own track with mute, solo and a fader. Set a loop above them to hear one part again and again.", show: "mixer" },
	{ id: "clean", heading: "Clean up what leaked through", text: "EasyAudio is built in, with its ten presets. Switch between Cleaned, Original and Removed to hear what it took out.", show: "cleanup" },
	{ id: "midi", heading: "Write any track as MIDI", text: <>The keys button on a track writes its notes as a <code>.mid</code> file, in time with the song.</>, show: "mixer" },
	{ id: "logic", heading: "Send it straight into Logic", text: "Send every stem to its own track in Logic Pro, bounce a mix, or drag a track to Finder.", show: "mixer" },
	{ id: "script", heading: "Script it", text: <>The <code>stems</code> command does everything the window does, from Terminal or a script.</>, show: "terminal" },
] as const;

const PICTURES = {
	options: <img src="options.png" width={1600} height={924} loading="lazy" alt="The card shown before a split: a slider from quick to smooth, the model's name above it and the time it will take below." />,
	mixer: <picture><source srcSet="mixer-dark.png" media="(prefers-color-scheme: dark)" /><img src="mixer.png" width={1600} height={1231} loading="lazy" alt="A song split into 12 stems, each on its own colored track with a fader, mute, solo and a MIDI button, and a loop set above them." /></picture>,
	cleanup: <img src="cleanup.png" width={1600} height={1231} loading="lazy" alt="The Clean Up panel beside four cleaned tracks, with a preset picker and a switch between Cleaned, Original and Removed." />,
	terminal: <pre className="terminal" tabIndex={0}><code>{`stems split song.wav --stems 12
stems record --seconds 60 --split
stems clean "my song" --stems vocals
stems midi "my song" bass bassline.mid
stems bounce "my song" mix.mp3 --stems drums,bass`}</code></pre>,
};

/** A list of what the app does. The open one has its picture beside it. */
function Features() {
	const [open, setOpen] = useState<string | null>("split");
	// With all of them closed, the last picture stays.
	const [shown, setShown] = useState<keyof typeof PICTURES>("options");
	function change(value: string | null) {
		setOpen(value);
		const feature = FEATURES.find((each) => each.id === value);
		if (feature) setShown(feature.show);
	}
	return (
		<div className="features">
			<Accordion value={open} onValueChange={change} headingLevel={3}>
				{FEATURES.map((each) => <AccordionItem key={each.id} value={each.id} heading={each.heading}><p>{each.text}</p></AccordionItem>)}
			</Accordion>
			<div className="stage" data-show={shown}>{PICTURES[shown]}</div>
		</div>
	);
}

export function App() {
	return (
		<GlassProvider>
			<nav className="top" aria-label="Stems">
				<a className="name" href="#top"><img src="icon.png" width={512} height={512} alt="" />Stems</a>
				<Button variant="plain" render={<a href={GITHUB} />}>GitHub</Button>
				<Button render={<a href="#install" />}>Install</Button>
			</nav>

			<header className="sheet hero" id="top">
				<div>
					<h1>Split any song into its instruments.</h1>
					<p className="lead">Stems is a Mac app that splits a song into 4, 6 or 12 stems, cleans them up and writes any track out as MIDI. It all runs on your Mac.</p>
					<div className="actions">
						<Button variant="prominent" size="large" render={<a href="#install" />}>Install with Homebrew <small>Apple silicon</small></Button>
					</div>
					<p className="fine">Free and open source. <a href={GITHUB}>Read the code on GitHub</a></p>
				</div>
				<img className="icon" src="icon.png" width={512} height={512} alt="" />
			</header>

			<main>
				<div className="sheet show">
					<picture className="window">
						<source srcSet="mixer-dark.png" media="(prefers-color-scheme: dark)" />
						<img src="mixer.png" width={1600} height={1231} fetchPriority="high" alt="The Stems window: a song split into 12 stems, each on its own colored track with a fader, mute, solo and a MIDI button, and a loop set above them." />
					</picture>
				</div>

				<section className="sheet">
					<h2 className="mid">4, 6 or 12 stems</h2>
					<p className="under">Pick how far to take the song apart, and see what you get.</p>
					<div className="panel">
						<StemPicker />
					</div>
				</section>

				<section className="sheet split">
					<h2 className="mid">What is Stems?</h2>
					<div>
						<p>Stems splits a song into its instruments. Open an audio file or record what the Mac is playing, pick how many stems, and play, solo, clean up or drag out the results. It runs on your Mac and works offline.</p>
						<p>All of its code is on GitHub under AGPL-3.0, for you to read, change and build. The models keep their makers' licenses: Demucs is MIT, and DeFormer and MuScriptor are free for non-commercial use.</p>
						<div className="actions">
							<Button render={<a href={GITHUB} />}>See the code</Button>
						</div>
						<p className="fine">Built on Demucs, DeFormer, EasyAudio and MuScriptor.</p>
					</div>
				</section>

				<section className="sheet">
					<h2 className="mid">See what you can do</h2>
					<Features />
				</section>

				<section className="sheet split close" id="install">
					<div>
						<h2 className="big">Install it with Homebrew</h2>
						<p className="under">Homebrew builds Stems on your Mac and fetches each model from its maker. It takes several minutes and a few gigabytes.</p>
					</div>
					<div>
						<div className="brew">
							{INSTALL.map((line) => <Command key={line}>{line}</Command>)}
						</div>
						<p className="fine">Stems needs Apple silicon, macOS 27 and Xcode. When it is done, <code>brew</code> says how to put the app in Applications and add MIDI. You can also <a href={`${GITHUB}#installing`}>build it by hand</a>.</p>
					</div>
				</section>
			</main>

			<footer>
				<div className="about">
					<a className="name" href="#top"><img src="icon.png" width={512} height={512} alt="" />Stems</a>
					<p>Split any song into its instruments, on your Mac.</p>
				</div>
				<div>
					<h2>Stems</h2>
					<a href="#install">Install</a>
					<a href={`${GITHUB}#installing`}>Build it by hand</a>
				</div>
				<div>
					<h2>Open source</h2>
					<a href={GITHUB}>GitHub</a>
					<a href={`${GITHUB}/issues`}>Report a problem</a>
					<a href={`${GITHUB}#license`}>License</a>
				</div>
			</footer>
		</GlassProvider>
	);
}
