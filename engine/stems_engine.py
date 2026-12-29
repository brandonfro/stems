#!/usr/bin/env python3
"""The Stems engine: separates one audio file into stems and reports progress as JSON lines on stdout.

    stems_engine.py options
    stems_engine.py split --option deformer_m --overlap 0.5 --input song.wav --out stems/ --models ~/Library/.../models
    stems_engine.py fetch --model deformer_s --models ~/Library/.../models
    stems_engine.py bounce --track drums.wav 0.8 --track bass.wav 1 --out mix.mp3

Every option cuts the song into windows, separates each one, and joins them with a weighted overlap-add, so
progress and the time left are known after the first window.

DeFormer (https://github.com/facebookresearch/DeFormer, CC BY-NC 4.0) is imported unchanged. Its released forward
pass holds all 12 stems and every frequency row in memory at once, which needs far more than a Mac has. Stems and
rows are independent everywhere except inside one attention sequence, so `lean_deformer` runs them in pieces, in
half precision. The weights and the arithmetic are the same.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
import urllib.request
from pathlib import Path

# id -> what the app shows and how the engine runs it. `overlap` is what it uses unless told otherwise. `rate` is processing seconds per second of audio, measured
# on an M3 MacBook with 16 GB; the app replaces it with this Mac's own figure after the first run of an option.
OPTIONS = [
    {"id": "demucs4", "name": "4 stems", "detail": "Drums, bass, vocals and everything else.",
     "family": "demucs", "modelName": "Demucs htdemucs", "model": "htdemucs", "overlap": 0.25, "rate": 0.09,
     "stems": ["drums", "bass", "other", "vocals"]},
    {"id": "demucs6", "name": "6 stems", "detail": "Adds guitar and piano.",
     "family": "demucs", "modelName": "Demucs htdemucs_6s", "model": "htdemucs_6s", "overlap": 0.25, "rate": 0.08,
     "stems": ["drums", "bass", "other", "vocals", "guitar", "piano"]},
    {"id": "deformer_s_quick", "name": "12 stems", "detail": "Twelve instrument families.",
     "family": "deformer", "modelName": "DeFormer-S", "model": "deformer_s", "overlap": 0.1, "rate": 16.0},
    {"id": "deformer_m", "name": "12 stems, best", "detail": "The larger model.",
     "family": "deformer", "modelName": "DeFormer-M", "model": "deformer_m", "overlap": 0.5, "rate": 56.0},
]
DEFORMER_STEMS = ["drums", "bass", "vocals", "piano", "ac_guitar", "e_guitar", "wind", "pitched_perc", "keys",
                  "sitar", "sfx", "strings"]
HUGGING_FACE = "https://huggingface.co/facebook/DeFormer/resolve/main/"
DEMUCS = "https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/"
CHECKPOINTS = {  # model -> address, file under --models, start of its sha256. The app lists the same files in Setup.swift.
    "htdemucs": (DEMUCS + "955717e8-8726e21a.th", "demucs/955717e8-8726e21a.th", "8726e21a"),
    "htdemucs_6s": (DEMUCS + "5c90dfd2-34c22ccb.th", "demucs/5c90dfd2-34c22ccb.th", "34c22ccb"),
    # sha256 from https://huggingface.co/facebook/DeFormer/blob/main/checksums.sha256
    "deformer_s": (HUGGING_FACE + "deformer_s.pt", "deformer_s.pt", "b29e871046261030f0d8a589d7d5f6db57b5779897cd9c0c4ede0c9f18dd2718"),
    "deformer_m": (HUGGING_FACE + "deformer_m.pt", "deformer_m.pt", "71e7349625f591af13ecfb2a6dee3411f80609be7066bb278826ef0952d6f7ae"),
}
NORMAL_DB = -1.0    # where --normalize puts the loudest moment
SILENT_DB = -60.0   # a stem whose loudest moment is below this holds nothing worth keeping


def say(event: str, **fields) -> None:
    print(json.dumps({"event": event, **fields}), flush=True)


def checkpoint(name: str, models: Path) -> Path:
    """A model's weights, downloaded once and checked against their published hash."""
    url, file, sha = CHECKPOINTS[name]
    path = models / file
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        part = path.with_name(path.name + ".part")
        with urllib.request.urlopen(url) as r, open(part, "wb") as f:
            total, got, digest, last = int(r.headers.get("Content-Length", 0)), 0, hashlib.sha256(), 0.0
            while block := r.read(1 << 20):
                f.write(block); digest.update(block); got += len(block)
                if time.time() - last > 0.2:
                    say("download", done=got, of=total); last = time.time()
        if not digest.hexdigest().startswith(sha):
            part.unlink()
            raise SystemExit(f"{path.name} did not match its published checksum; nothing was kept")
        part.rename(path)
    return path


def lean_deformer(model, device: str):
    """A function [1, C, L] -> [K, C, L] that runs the released DeFormer within a Mac's memory."""
    import torch
    from deformer.model import blocks, layers

    budget = 0.1e9   # bytes of attention scores per call; smaller is no slower on Apple GPUs
    attention = layers.JointAttention.forward

    def attention_in_pieces(self, x, ids):
        n = x.shape[1]
        rows = max(1, int(budget / (self.num_heads * n * n * x.element_size() * 2)))
        if x.shape[0] <= rows:
            return attention(self, x, ids)
        return torch.cat([attention(self, x[i:i + rows], ids) for i in range(0, x.shape[0], rows)])

    mlp = layers.ResidualMLP.forward

    def mlp_in_pieces(self, x):
        axis = 0 if x.dim() == 3 else 1
        n = x.shape[axis]
        step = max(1, n // 12)
        return torch.cat([mlp(self, x.narrow(axis, i, min(step, n - i))) for i in range(0, n, step)], dim=axis)

    layers.JointAttention.forward = attention_in_pieces
    layers.ResidualMLP.forward = mlp_in_pieces
    half = device != "cpu"

    @torch.no_grad()
    def separate(mix):
        length = mix.shape[-1]
        spec = model._stft(torch.nn.functional.pad(mix, (0, model.cfg.stft_padding())))
        with torch.autocast(device, dtype=torch.float16, enabled=half):
            latent, levels = model._encode(spec)
            slots = model.bottleneck(latent)                      # [1, K, Fr, T, C]
            out = []
            for k in range(model.n_slots):                        # the decoder is shared, so one stem at a time
                x = slots[:, k].permute(0, 3, 1, 2)
                for fusion, up, (skip, sizes, sizes_in) in zip(model.fusions, model.upsamplers, reversed(levels)):
                    x = fusion(x, skip)
                    x = up.slots[k](x, sizes, sizes_in) if isinstance(up, blocks.PerSlotReadout) else up(x, sizes, sizes_in)
                out.append(x.float())
        return model._istft(torch.cat(out), 1)[0, ..., :length]

    return separate


def load(option: dict, models: Path, device: str):
    """(window function [1, C, L] -> [K, C, L], window length in samples, sample rate, stem names)."""
    import torch
    if option["family"] == "deformer":
        from deformer import load_model
        model = load_model(checkpoint(option["model"], models), device)
        return lean_deformer(model, device), model.cfg.segment_samples, model.cfg.sample_rate, list(model.cfg.sources)
    from demucs.apply import apply_model
    from demucs.pretrained import get_model
    file = checkpoint(option["model"], models)
    model = get_model(file.stem.split("-")[0], repo=file.parent).to(device).eval()

    @torch.no_grad()
    def separate(mix):
        return apply_model(model, mix, device=device, split=False, shifts=0)[0]

    inner = model.models[0] if hasattr(model, "models") else model   # the release wraps one model in a bag
    return separate, int(float(inner.segment) * model.samplerate), model.samplerate, list(model.sources)


def split(option: dict, source: Path, out: Path, models: Path, device: str, normalize: bool = False) -> None:
    import numpy as np
    import soundfile as sf
    import torch
    import torchaudio

    started = time.time()
    data, rate = sf.read(str(source), dtype="float32", always_2d=True)
    wav = torch.from_numpy(np.ascontiguousarray(data.T))            # [channels, samples]
    wav = wav[:2] if wav.shape[0] > 1 else wav.repeat(2, 1)
    samples_in = wav.shape[-1]
    ceiling = 10 ** (NORMAL_DB / 20)
    if normalize and (loudest := float(wav.abs().max())) > 1e-6:
        wav = wav * (ceiling / loudest)
    say("loading", option=option["id"])
    separate, seg, model_rate, names = load(option, models, device)
    if rate != model_rate:
        wav = torchaudio.functional.resample(wav, rate, model_rate)
    n = wav.shape[-1]
    wav = torch.nn.functional.pad(wav, (0, max(0, seg - n)))

    hop = max(1, round(seg * (1 - option["overlap"])))
    starts = list(range(0, max(wav.shape[-1] - seg, 0) + 1, hop))
    if starts[-1] + seg < wav.shape[-1]:
        starts.append(wav.shape[-1] - seg)
    weight = torch.hann_window(seg, periodic=True).clamp_min(1e-2)
    acc = torch.zeros(len(names), 2, wav.shape[-1])
    norm = torch.zeros(wav.shape[-1])
    say("start", windows=len(starts), audio_seconds=samples_in / rate)
    began = time.time()
    for i, s in enumerate(starts):
        stems = separate(wav[None, :, s:s + seg].to(device)).float().cpu()
        acc[..., s:s + seg] += stems * weight
        norm[s:s + seg] += weight
        say("window", done=i + 1, of=len(starts), seconds=time.time() - began)
    stems = (acc / norm.clamp_min(1e-8))[..., :n]
    if normalize:      # a stem can peak above the song it came from; turn all of them down alike rather than clip it
        stems = stems * min(1.0, ceiling / max(float(stems.abs().max()), 1e-6))

    out.mkdir(parents=True, exist_ok=True)
    written = []
    for name, stem in zip(names, stems):
        if rate != model_rate:
            stem = torchaudio.functional.resample(stem, model_rate, rate)
        stem = stem[..., :samples_in]
        peak = float(stem.abs().max())
        peak_db = 20 * float(np.log10(max(peak, 1e-9)))
        if peak_db < SILENT_DB:
            written.append({"name": name, "peak_db": round(peak_db, 1), "path": None})
            continue
        path = out / f"{name}.wav"
        sf.write(str(path), stem.numpy().T, rate, subtype="PCM_24")
        written.append({"name": name, "peak_db": round(peak_db, 1), "path": str(path)})
    say("done", stems=written, seconds=time.time() - started, split_seconds=time.time() - began,
        audio_seconds=samples_in / rate)


def bounce(tracks: list[tuple[str, float]], out: Path) -> None:
    """Mixes the tracks, each at its level, into one 24-bit WAV or 320 kbps MP3. A mix that would clip is turned down."""
    import numpy as np
    import soundfile as sf

    files = [(sf.SoundFile(path), gain) for path, gain in tracks]
    rate, frames = files[0][0].samplerate, max(f.frames for f, _ in files)

    def blocks(size: int = 1 << 18):
        for f, _ in files:
            f.seek(0)
        for start in range(0, frames, size):
            mix = np.zeros((min(size, frames - start), 2), dtype="float32")
            for f, gain in files:
                data = f.read(len(mix), dtype="float32", always_2d=True)
                mix[:len(data)] += data * gain
            yield mix

    peak = max(float(np.abs(b).max()) for b in blocks())
    scale = 1 / max(1.0, peak)
    mp3 = out.suffix.lower() == ".mp3"
    kind = dict(format="MP3", subtype="MPEG_LAYER_III", bitrate_mode="CONSTANT", compression_level=0.0) if mp3 else dict(format="WAV", subtype="PCM_24")
    part = out.with_name(f".{out.name}.part")
    resample = mp3 and rate not in (32000, 44100, 48000)      # MP3 has no higher rates
    try:
        with sf.SoundFile(str(part), "w", samplerate=48000 if resample else rate, channels=2, **kind) as f:
            if resample:
                import torch
                import torchaudio
                whole = torch.from_numpy(np.concatenate([b * scale for b in blocks()]).T)
                f.write(torchaudio.functional.resample(whole, rate, 48000).numpy().T)
            else:
                for b in blocks():
                    f.write(b * scale)
        part.replace(out)
    finally:
        part.unlink(missing_ok=True)


def main() -> None:
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="command", required=True)
    sub.add_parser("options")
    s = sub.add_parser("split")
    s.add_argument("--option", required=True, choices=[o["id"] for o in OPTIONS])
    s.add_argument("--overlap", type=float, help="how much each window overlaps the next, 0 to 0.95")
    s.add_argument("--normalize", action="store_true", help="bring the song's loudest moment to -1 dBFS first")
    s.add_argument("--input", required=True, type=Path)
    s.add_argument("--out", required=True, type=Path)
    s.add_argument("--models", required=True, type=Path)
    s.add_argument("--device", default=None)
    f = sub.add_parser("fetch")
    f.add_argument("--model", required=True, choices=list(CHECKPOINTS))
    f.add_argument("--models", required=True, type=Path)
    b = sub.add_parser("bounce")
    b.add_argument("--track", required=True, action="append", nargs=2, metavar=("FILE", "LEVEL"))
    b.add_argument("--out", required=True, type=Path)
    args = p.parse_args()
    if args.command == "fetch":
        checkpoint(args.model, args.models)
        return
    if args.command == "bounce":
        bounce([(path, float(level)) for path, level in args.track], args.out)
        return
    if args.command == "options":
        for o in OPTIONS:
            o.setdefault("stems", DEFORMER_STEMS)
        print(json.dumps(OPTIONS))
        return
    import torch
    device = args.device or ("mps" if torch.backends.mps.is_available() else "cpu")
    option = dict(next(o for o in OPTIONS if o["id"] == args.option))
    if args.overlap is not None:
        if not 0 <= args.overlap <= 0.95:
            p.error("--overlap must be from 0 to 0.95")
        option["overlap"] = args.overlap
    try:
        split(option, args.input, args.out, args.models, device, args.normalize)
    except SystemExit:
        raise
    except Exception as e:   # the app shows this line; the traceback goes to stderr for the log
        import traceback
        traceback.print_exc()
        say("error", message=f"{type(e).__name__}: {e}")
        sys.exit(1)


if __name__ == "__main__":
    main()
