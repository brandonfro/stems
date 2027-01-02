import { type CSSProperties, useState } from "react";
import { Button, Card, GlassProvider, Segment, SegmentedControl, Toaster, Toolbar, ToolbarGroup, toast } from "refract-ui";

const GITHUB = "https://github.com/brandonfro/stems";
const INSTALL = "brew trust brandonfro/tap\nbrew install brandonfro/tap/stems";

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

function Install() {
	async function copy() {
		try {
			await navigator.clipboard.writeText(INSTALL);
			toast({ title: "Copied", description: "Paste the two lines into Terminal." });
		} catch {
			toast({ title: "Couldn't copy", description: "Select the two lines and copy them yourself.", tone: "danger" });
		}
	}
	return (
		<Card className="brew" actions={<Button variant="prominent" onClick={copy}>Copy</Button>}>
			<pre tabIndex={0}><code>{INSTALL}</code></pre>
		</Card>
	);
}

export function App() {
	return (
		<GlassProvider>
			<Toolbar className="bar" label="Stems">
				<ToolbarGroup>
					<Button variant="plain" render={<a href="#install" />}>Install</Button>
					<Button variant="plain" render={<a href={GITHUB} />}>GitHub</Button>
				</ToolbarGroup>
			</Toolbar>

			<header className="sheet hero">
				<img className="icon" src="icon.png" width={512} height={512} alt="" />
				<h1>Stems</h1>
				<p className="line">Split any song into its instruments. <span>It all runs on your Mac.</span></p>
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
					<h2 className="mid">Take the stems with you</h2>
					<div className="more">
						<Card heading="Any track as MIDI" headingLevel={3} description={<>The keys button on a track writes its notes as a <code>.mid</code> file, in time with the song.</>} />
						<Card heading="Straight into Logic" headingLevel={3} description="Send every stem to its own track in Logic Pro, bounce a mix, or drag a track to Finder." />
						<Card heading="Record what's playing" headingLevel={3} description="Capture whatever the Mac is playing and split that, with no driver to install." />
						<Card heading="Script it" headingLevel={3} description={<>The <code>stems</code> command does everything the window does.<code className="own">stems split song.wav --stems 12</code></>} />
					</div>
				</section>

				<section className="sheet install" id="install">
					<h2 className="mid">Install it with Homebrew</h2>
					<p>Homebrew builds Stems on your Mac and fetches each model from its maker. It takes several minutes and a few gigabytes.</p>
					<Install />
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
			<Toaster />
		</GlassProvider>
	);
}
