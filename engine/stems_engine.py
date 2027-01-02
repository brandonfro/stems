#!/usr/bin/env python3
"""The Stems engine: separates one audio file into stems and reports progress as JSON lines on stdout.

    stems_engine.py options
    stems_engine.py split --option deformer_m --overlap 0.5 --input song.wav --out stems/ --models ~/Library/.../models
    stems_engine.py fetch --model deformer_s --models ~/Library/.../models
    stems_engine.py bounce --track drums.wav 0.8 --track bass.wav 1 --out mix.mp3
    stems_engine.py midi --input bass.wav --stem bass --tempo-from drums.wav bass.wav --out bass.mid --models ~/Library/.../models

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
# on an M3 MacBook with 16 GB (deformer_m estimated from the old engine's time and deformer_s's gain); the app replaces it with this Mac's own figure after the first run of an option.
OPTIONS = [
    {"id": "demucs4", "name": "4 stems", "detail": "Drums, bass, vocals and everything else.",
     "family": "demucs", "modelName": "Demucs htdemucs", "model": "htdemucs", "overlap": 0.25, "rate": 0.09,
     "stems": ["drums", "bass", "other", "vocals"]},
    {"id": "demucs6", "name": "6 stems", "detail": "Adds guitar and piano.",
     "family": "demucs", "modelName": "Demucs htdemucs_6s", "model": "htdemucs_6s", "overlap": 0.25, "rate": 0.08,
     "stems": ["drums", "bass", "other", "vocals", "guitar", "piano"]},
    {"id": "deformer_s_quick", "name": "12 stems", "detail": "Twelve instrument families.",
     "family": "deformer", "modelName": "DeFormer-S", "model": "deformer_s", "overlap": 0.1, "rate": 12.0},
    {"id": "deformer_m", "name": "12 stems, best", "detail": "The larger model.",
     "family": "deformer", "modelName": "DeFormer-M", "model": "deformer_m", "overlap": 0.5, "rate": 43.0},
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


# Attention's queries, keys and values, made ready in one pass over memory: [R, L, 3, H, D] -> three of [R, H, L, D], with
# the RMS norm and the rotary embedding on the first two. PyTorch takes about ten passes for the same, a quarter of the time
# attention takes on an M2 Max.
READY = """
#include <metal_stdlib>
using namespace metal;
kernel void ready(device const half* qkv [[buffer(0)]], device half* q [[buffer(1)]], device half* k [[buffer(2)]], device half* v [[buffer(3)]],
                  device const float* q_scale [[buffer(4)]], device const float* k_scale [[buffer(5)]],
                  device const float* cosines [[buffer(6)]], device const float* sines [[buffer(7)]],
                  constant uint4& n [[buffer(8)]], constant float& eps [[buffer(9)]], uint3 at [[thread_position_in_grid]]) {
  const uint l = at.x, h = at.y, r = at.z, L = n.x, H = n.y, D = n.z;
  const ulong from = (ulong(r) * L + l) * 3 * H * D, to = ((ulong(r) * H + h) * L + l) * D;
  device const half* in[2] = {qkv + from + h * D, qkv + from + (H + h) * D};
  device half* out[2] = {q + to, k + to};
  device const float* scale[2] = {q_scale, k_scale};
  device const float* c = cosines + l * D; device const float* s = sines + l * D;
  for (uint w = 0; w < 2; w++) {
    float sum = 0;
    for (uint i = 0; i < D; i += 4) { const float4 x = float4(*(device const packed_half4*)(in[w] + i)); sum += dot(x, x); }
    const float g = rsqrt(sum / D + eps);
    for (uint i = 0; i < D; i += 2) {
      const float a = in[w][i] * g * scale[w][i], b = in[w][i + 1] * g * scale[w][i + 1];
      out[w][i] = half(a * c[i] - b * s[i]);
      out[w][i + 1] = half(b * c[i + 1] + a * s[i + 1]);
    }
  }
  device const half* from_v = qkv + from + (2 * H + h) * D;
  for (uint i = 0; i < D; i += 4) *(device packed_half4*)(v + to + i) = *(device const packed_half4*)(from_v + i);
}
"""


def memory() -> int:
    """Bytes of memory this Mac has."""
    import os
    return os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES")


NEURAL_TOKENS = 16384   # how many positions the Neural Engine takes at a time


def neural_layers(model, name: str, models: Path) -> int:
    """Hands DeFormer's position-wise layers to the Neural Engine, which works alongside the GPU. Returns how many.

    Each is made into a Core ML model the first time and kept beside the weights. The norm and the sum around it stay on the
    GPU in full precision, so the results are as close to full precision as the GPU's own.
    """
    import os
    import shutil
    import tempfile
    import threading
    import coremltools as ct
    import numpy as np
    import torch
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.mil import types
    from deformer.model.layers import ResidualMLP

    def convert(mlp, width: int):       # as convolutions, the form the Neural Engine is fast at
        def half(t):
            return t.detach().cpu().numpy().astype(np.float16)

        @mb.program(input_specs=[mb.TensorSpec(shape=(1, width, 1, NEURAL_TOKENS), dtype=types.fp16)], opset_version=ct.target.macOS15)
        def program(x):
            h = mb.conv(x=x, weight=half(mlp[0].weight)[:, :, None, None], bias=half(mlp[0].bias))
            h = mb.gelu(x=h, mode="EXACT")
            return mb.conv(x=h, weight=half(mlp[2].weight)[:, :, None, None], bias=half(mlp[2].bias), name="y")

        return ct.convert(program, convert_to="mlprogram", compute_units=ct.ComputeUnit.CPU_AND_NE, minimum_deployment_target=ct.target.macOS15)

    folder = Path(os.environ.get("STEMS_NEURAL") or models / "neural")     # the app's own models can't be added to
    folder.mkdir(parents=True, exist_ok=True)
    turn = threading.Lock()             # one piece at a time; more only wait inside Core ML

    def hand_over(module, file: Path):
        width = module.mlp[0].in_features
        if not file.exists():
            made = convert(module.mlp, width)
            with tempfile.TemporaryDirectory(dir=folder) as aside:
                shutil.copytree(made.get_compiled_model_path(), Path(aside) / file.name)
                (Path(aside) / file.name).rename(file)
        neural, norm = ct.models.CompiledMLModel(str(file), compute_units=ct.ComputeUnit.CPU_AND_NE), module.norm

        def forward(x):
            h = norm(x).flatten(0, -2).half()
            n = h.shape[0]
            h = torch.nn.functional.pad(h, (0, 0, 0, -n % NEURAL_TOKENS)).view(-1, NEURAL_TOKENS, width).transpose(1, 2).contiguous().cpu().numpy()
            y = np.empty_like(h)
            for i in range(len(h)):
                with turn:
                    y[i] = neural.predict({"x": h[i][None, :, None, :]})["y"][0, :, 0, :]
            return x + torch.from_numpy(y).to(x.device).transpose(1, 2).reshape(-1, width)[:n].view_as(x)

        module.forward = forward

    # Not the two in the decoder: they'd save 2% more, but there the Neural Engine's rounding comes through 15 dB louder.
    found = [m for m in model.bottleneck.modules() if isinstance(m, ResidualMLP)]
    for i, module in enumerate(found):
        hand_over(module, folder / f"{name}_{i}.mlmodelc")
    return len(found)


def lean_deformer(model, device: str):
    """A function [1, C, L] -> [K, C, L] that runs the released DeFormer within a Mac's memory."""
    import torch
    from deformer.model import blocks, layers

    # Bytes of attention scores per call. Several rows at once keep a big GPU busy; a Mac with little memory can't spare it.
    budget = 1.6e9 if memory() > 30e9 else 0.1e9
    released = getattr(layers.JointAttention, "released", layers.JointAttention.forward)
    library = torch.mps.compile_shader(READY) if torch.backends.mps.is_available() else None
    turns = {}      # the rotary embedding's cosines and sines, the same for every call of a layer

    def attention(self, x, ids):
        if x.device.type != "mps":
            return released(self, x, ids)
        r, n, c = x.shape
        if id(ids) not in turns:
            turns[id(ids)] = [t.float().contiguous() for t in self.rope(ids)]
        qkv = self.qkv(x).half().contiguous()
        q, k, v = (torch.empty(r, self.num_heads, n, self.head_dim, device=x.device, dtype=torch.float16) for _ in range(3))
        library.ready(qkv, q, k, v, self.q_norm.scale.float(), self.k_norm.scale.float(), *turns[id(ids)],
                      [n, self.num_heads, self.head_dim, 0], self.q_norm.eps, threads=(n, self.num_heads, r), arg_casts={8: "int32"})
        return self.out(torch.nn.functional.scaled_dot_product_attention(q, k, v).transpose(1, 2).reshape(r, n, c))

    def attention_in_pieces(self, x, ids):
        n = x.shape[1]
        rows = max(1, int(budget / (self.num_heads * n * n * x.element_size() * 2)))
        if x.shape[0] <= rows:
            return attention(self, x, ids)
        return torch.cat([attention(self, x[i:i + rows], ids) for i in range(0, x.shape[0], rows)])

    mlp = getattr(layers.ResidualMLP, "released", layers.ResidualMLP.forward)

    def mlp_in_pieces(self, x):
        axis = 0 if x.dim() == 3 else 1
        n = x.shape[axis]
        step = max(1, n // 12)
        return torch.cat([mlp(self, x.narrow(axis, i, min(step, n - i))) for i in range(0, n, step)], dim=axis)

    layers.JointAttention.released, layers.ResidualMLP.released = released, mlp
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

    separate.model = model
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


def workers(option: dict, models: Path, device: str, separate, windows: int) -> list:
    """Who separates the windows: (function, whether it is the slow helper). One on the GPU, and on a Mac with memory to spare for
    DeFormer, two on the GPU that hand part of their work to the Neural Engine and wait for it in turn, and one on the CPU."""
    def on(where, run):
        return lambda x: run(x.to(where)).float().cpu()

    crew = [(on(device, separate), False)]
    if option["family"] != "deformer" or device != "mps" or memory() < 48e9 or windows < 4:
        return crew
    try:
        neural_layers(separate.model, option["model"], models)
        crew.append((on(device, separate), False))
    except Exception as e:      # no Core ML tools, or a layer it can't make: the GPU does it all
        print(f"without the Neural Engine: {type(e).__name__}: {e}", file=sys.stderr)
    helper, *_ = load(option, models, "cpu")
    crew.append((on("cpu", helper), True))
    return crew


def share(crew: list, count: int, window, add, report) -> None:
    """Separates every window, each by whoever is free. The slow helper only takes one while the others would still be busy
    when it is finished, so nobody waits for it at the end."""
    import threading

    lock, left, done, problems = threading.Lock(), list(range(count)), 0, []
    fast = sum(not slow for _, slow in crew)
    began, helper_time, by_fast = time.time(), None, 0

    def take(slow: bool):
        if problems or not left:
            return None
        if slow:
            pace = (time.time() - began) / by_fast if by_fast else None      # seconds the others need for each window
            if len(left) < 10 if helper_time is None or pace is None else len(left) * pace < helper_time * 1.1:
                return None
            return left.pop()
        return left.pop(0)

    def work(run, slow: bool) -> None:
        nonlocal done, helper_time, by_fast
        while True:
            with lock:
                i = take(slow)
            if i is None:
                return
            started = time.time()
            try:
                stems = run(window(i))
            except Exception as e:
                with lock:
                    if slow:            # the others can do without it
                        left.append(i)
                        print(f"without the CPU: {type(e).__name__}: {e}", file=sys.stderr)
                    else:
                        problems.append(e)
                return
            with lock:
                add(i, stems)
                done += 1
                if slow:
                    helper_time = time.time() - started
                else:
                    by_fast += 1
                if by_fast >= fast or done == count:        # the first ones finish together, and say nothing about the pace alone
                    report(done)

    threads = [threading.Thread(target=work, args=member, daemon=True) for member in crew[1:]]
    for thread in threads:
        thread.start()
    work(*crew[0])
    for thread in threads:
        if not problems:
            thread.join()
    if problems:
        raise problems[0]
    if left:        # handed back by the helper after the others had finished
        work(*crew[0])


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
    crew = workers(option, models, device, separate, len(starts))
    say("start", windows=len(starts), audio_seconds=samples_in / rate)
    began = time.time()

    def add(i: int, stems) -> None:
        s = starts[i]
        acc[..., s:s + seg] += stems * weight
        norm[s:s + seg] += weight

    def window(i: int):
        return wav[None, :, starts[i]:starts[i] + seg]

    share(crew, len(starts), window, add, lambda done: say("window", done=done, of=len(starts), seconds=time.time() - began))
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


# What MuScriptor may write for a stem whose instrument is known, so leakage from the other stems doesn't come out as
# notes on instruments of its own. Its names, from muscriptor.tokenizer.mt3. Stems that can hold anything are left open.
INSTRUMENTS = {
    "drums": ["drums"], "bass": ["acoustic_bass", "electric_bass"], "vocals": ["voice"],
    "piano": ["acoustic_piano", "electric_piano"], "ac_guitar": ["acoustic_guitar"],
    "e_guitar": ["clean_electric_guitar", "distorted_electric_guitar"],
    "guitar": ["acoustic_guitar", "clean_electric_guitar", "distorted_electric_guitar"],
}
MUSCRIPTOR = "muscriptor"                       # under --models: model.safetensors, config.json and the beat tracker's checkpoint
BEATS = "beat_this-final0.ckpt"


# MARK: tempo and key

NOTES = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
# Krumhansl and Kessler's profiles: how well each of the twelve notes fits a major and a minor key on C.
MAJOR = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
MINOR = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
UNPITCHED = {"drums", "sfx"}      # stems that say nothing about the key
# A song holds its tempo when every 20 seconds of it is within this share of the whole song's.
STEADY = 0.012


def _frames(x, size: int, hop: int):
    import numpy as np
    n = 1 + (len(x) - size) // hop
    return x[np.arange(size)[None, :] + hop * np.arange(n)[:, None]]


def onset_envelope(x, rate: int, size: int = 1024, hop: int = 128):
    """How much new sound starts in each frame: the rise in loudness across frequencies. Comes with its frames per second."""
    import numpy as np
    rise = np.zeros(0)
    for start in range(0, len(x) - size, hop * 4096):      # in pieces, to keep a long song's spectrum out of memory
        piece = x[start:start + hop * 4096 + size]
        spectrum = np.abs(np.fft.rfft(_frames(piece, size, hop) * np.hanning(size), axis=1))
        rise = np.concatenate([rise, np.maximum(np.diff(np.log1p(100 * spectrum), axis=0), 0).sum(axis=1)])
    return rise - rise.mean(), rate / hop


def _strength(envelope, fps: float, bpms):
    """How strongly the onsets repeat at each tempo: the envelope's spectrum at the beat, its half and its quarter."""
    import numpy as np
    t = np.arange(len(envelope)) / fps
    total = np.zeros(len(bpms))
    for h in (1, 2, 4):
        for start in range(0, len(bpms), 64):
            f = h * np.asarray(bpms[start:start + 64]) / 60.0
            total[start:start + 64] += np.abs(np.exp(-2j * np.pi * f[:, None] * t[None, :]) @ envelope)
    return total


def refine_tempo(envelope, fps: float, about: float) -> float:
    """The tempo near `about` at which the onsets repeat most strongly. A beat tracker places each beat on a grid of 50 a
    second; this reads every onset in the song at once, and on a drum machine comes within 0.01 BPM."""
    import numpy as np
    coarse = np.arange(about * 0.96, about * 1.04, 0.01)
    best = coarse[_strength(envelope, fps, coarse).argmax()]
    fine = np.arange(best - 0.02, best + 0.02, 0.0005)
    return float(fine[_strength(envelope, fps, fine).argmax()])


def local_tempos(envelope, fps: float, about: float, seconds: float = 20.0) -> list[float]:
    """The tempo of each stretch of the song, to see whether it holds still."""
    import numpy as np
    size, found = int(seconds * fps), []
    grid = np.arange(about * 0.94, about * 1.06, 0.05)
    for start in range(0, len(envelope) - size + 1, size // 2):
        part = envelope[start:start + size]
        if part.max() > 0.05 * envelope.max():      # not a silent stretch
            found.append(float(grid[_strength(part - part.mean(), fps, grid).argmax()]))
    return found


def pitch_classes(x, rate: int, size: int = 16384, hop: int = 8192):
    """How much of each of the twelve notes is in the sound, whatever it is tuned to."""
    import numpy as np
    freqs = np.fft.rfftfreq(size, 1 / rate)
    keep = (freqs >= 55.0) & (freqs <= 2000.0)
    spectrum = np.zeros(int(keep.sum()))
    for start in range(0, len(x) - size, hop * 256):
        spectrum += (np.abs(np.fft.rfft(_frames(x[start:start + hop * 256 + size], size, hop) * np.hanning(size), axis=1)) ** 2)[:, keep].sum(axis=0)
    pitch = 12 * np.log2(freqs[keep] / 440.0) + 69
    best, out = -1.0, np.zeros(12)
    for cents in range(-50, 50, 5):        # the tuning that puts the most of the sound on the notes
        shifted = pitch - cents / 100
        near = np.abs(shifted - np.round(shifted)) < 0.25
        bins = np.bincount(np.round(shifted[near]).astype(int) % 12, weights=spectrum[near], minlength=12)
        if bins.sum() > best:
            best, out = bins.sum(), bins
    return out


def key_of(classes) -> tuple[str, str, float]:
    """The key whose profile the notes fit best, the runner-up, and how far ahead the winner is."""
    import numpy as np
    scores = sorted(((float(np.corrcoef(np.roll(profile, tonic), classes)[0, 1]), f"{NOTES[tonic]} {mode}")
                     for tonic in range(12) for mode, profile in (("major", MAJOR), ("minor", MINOR))), reverse=True)
    return scores[0][1], scores[1][1], scores[0][0] - scores[1][0]


def measure(files: list[Path], beats: Path) -> dict:
    """A song's tempo and key from its stems. The beat tracker hears the whole mix and says roughly how fast it is; the drums
    (or the mix without them) then give the tempo exactly when the song holds it, and the range it moves in when it doesn't.
    `grid` is the tracker's own answer, for writing MIDI."""
    import numpy as np
    import soundfile as sf
    import torch
    from muscriptor.utils.beats import BeatDetectionError, detect_grid
    if not beats.exists():      # the beat tracker's checkpoint, which its makers give to anyone
        from huggingface_hub import hf_hub_download
        import shutil
        beats.parent.mkdir(parents=True, exist_ok=True)
        hf_hub_download(repo_id="MuScriptor/assets", filename=beats.name, local_dir=beats.parent)
        shutil.rmtree(beats.parent / ".cache", ignore_errors=True)
    parts, rate = {}, 0
    for file in files:
        data, rate = sf.read(str(file), dtype="float32", always_2d=True)
        parts[file.stem] = data.mean(axis=1)
    longest = max(len(x) for x in parts.values())
    parts = {name: np.pad(x, (0, longest - len(x))) for name, x in parts.items()}
    mix = sum(parts.values())
    found: dict = {"bpm": None, "steady": False, "low": None, "high": None, "beats_per_bar": None, "key": None, "also": None, "grid": None}

    try:
        grid = detect_grid(torch.from_numpy(mix)[None], rate, checkpoint=str(beats))
    except BeatDetectionError as e:     # no beat to follow
        print(f"without a tempo: {e}", file=sys.stderr)
        grid = None
    if grid is not None:
        drums = parts.get("drums")
        heard = drums if drums is not None and len(parts) > 1 and np.abs(drums).max() > 0.02 else mix
        envelope, fps = onset_envelope(heard, rate)
        exact = refine_tempo(envelope, fps, grid.bpm)
        stretches = local_tempos(envelope, fps, grid.bpm) or [exact]
        steady = grid.steady and max(abs(t - exact) for t in stretches) <= STEADY * exact
        found.update(grid=grid, steady=steady, beats_per_bar=grid.beats_per_bar, bpm=round(exact, 2) if steady else round(grid.bpm, 1),
                     low=round(min(stretches), 1), high=round(max(stretches), 1))

    pitched = [x for name, x in parts.items() if name not in UNPITCHED] if len(parts) > 1 else [mix]
    if pitched and np.abs(sum(pitched)).max() > 0.02:
        key, second, lead = key_of(pitch_classes(sum(pitched), rate))
        found.update(key=key, also=second if lead < 0.1 else None)
    return found


def midi(source: Path, out: Path, models: Path, stem: str | None, tempo_from: list[Path], device: str | None) -> None:
    """Writes the notes played in one stem as a MIDI file, with MuScriptor (https://github.com/muscriptor/muscriptor, weights
    CC BY-NC 4.0).

    The tempo and bar lines come from `tempo_from` mixed together, which is the whole song when it is every stem, so the MIDI
    files of one song's stems line up with each other and with the audio.
    """
    folder = models / MUSCRIPTOR
    if not (folder / "model.safetensors").exists():
        raise SystemExit(f"MuScriptor's model isn't at {folder}")
    from muscriptor import TranscriptionModel
    from muscriptor.events import NoteStartEvent, ProgressEvent

    started = time.time()
    say("loading")
    model = TranscriptionModel.load_model(folder / "model.safetensors", device=device)

    import dataclasses
    found = measure(tempo_from or [source], folder / BEATS)
    grid = found["grid"]
    if grid is not None and found["steady"]:
        grid = dataclasses.replace(grid, bpm=found["bpm"])

    began, events = time.time(), []
    for event in model.transcribe(str(source), instruments=INSTRUMENTS.get(stem or "")):
        if isinstance(event, ProgressEvent):
            if event.completed == 0:
                say("start", windows=event.total)
            else:
                say("window", done=event.completed, of=event.total, seconds=time.time() - began)
        events.append(event)
    onsets = [e.start_time for e in events if isinstance(e, NoteStartEvent)]
    if not onsets:
        raise SystemExit("No notes were found in it.")
    if grid is not None:
        grid = grid.with_onset_delay(onsets)
    part = out.with_name(f".{out.name}.part")
    try:
        part.write_bytes(with_key(model.events_to_midi_bytes(iter(events), beat_grid=grid), found["key"]))
        part.replace(out)
    finally:
        part.unlink(missing_ok=True)
    say("midi", path=str(out), notes=len(onsets), bpm=round(grid.bpm, 2) if grid is not None else None, key=found["key"], seconds=time.time() - started)


def with_key(data: bytes, key: str | None) -> bytes:
    """The MIDI file with its key signature written in, so a notation or piano roll view opens in the right key."""
    if key is None:
        return data
    import io
    import mido
    file = mido.MidiFile(file=io.BytesIO(data))
    note, mode = key.split()
    file.tracks[0].insert(0, mido.MetaMessage("key_signature", key=note + ("m" if mode == "minor" else ""), time=0))
    out = io.BytesIO()
    file.save(file=out)
    return out.getvalue()


MIDI_FILES = [("MuScriptor/assets", BEATS), ("MuScriptor/muscriptor-medium", "config.json"), ("MuScriptor/muscriptor-medium", "model.safetensors")]
MIDI_STEPS = "Accept its license at https://huggingface.co/MuScriptor/muscriptor-medium, run uvx hf auth login, then try again."
MIDI_HELP = {
    "GatedRepoError": "MuScriptor's makers give its model only to an account that has accepted its license. " + MIDI_STEPS,
    "LocalTokenNotFoundError": "MuScriptor's model needs a Hugging Face login. " + MIDI_STEPS,
}


def fetch_midi(folder: Path) -> None:
    """MuScriptor's files, downloaded with this Mac's Hugging Face login. The weights come last, so a folder with them is whole."""
    import shutil
    from huggingface_hub import hf_hub_download
    folder.mkdir(parents=True, exist_ok=True)
    try:
        for repo, file in MIDI_FILES:
            if not (folder / file).exists():
                hf_hub_download(repo_id=repo, filename=file, local_dir=folder)
    finally:
        shutil.rmtree(folder / ".cache", ignore_errors=True)      # the downloader's notes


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
    a = sub.add_parser("measure")
    a.add_argument("--stems", required=True, nargs="+", type=Path, help="every stem of the song")
    a.add_argument("--beats", required=True, type=Path, help="the beat tracker's checkpoint, downloaded there when it is missing")
    g = sub.add_parser("fetch-midi")
    g.add_argument("--models", required=True, type=Path, help="the folder MuScriptor's files go in")
    b = sub.add_parser("bounce")
    b.add_argument("--track", required=True, action="append", nargs=2, metavar=("FILE", "LEVEL"))
    b.add_argument("--out", required=True, type=Path)
    m = sub.add_parser("midi")
    m.add_argument("--input", required=True, type=Path)
    m.add_argument("--out", required=True, type=Path)
    m.add_argument("--models", required=True, type=Path)
    m.add_argument("--stem", help="the stem's name, when it says which instrument to expect")
    m.add_argument("--tempo-from", nargs="*", type=Path, default=[], help="audio to take the tempo from, mixed together")
    m.add_argument("--device", default=None)
    args = p.parse_args()
    if args.command == "midi":
        try:
            midi(args.input, args.out, args.models, args.stem, args.tempo_from, args.device)
        except SystemExit as e:
            say("error", message=str(e))
            sys.exit(1)
        except Exception as e:
            import traceback
            traceback.print_exc()
            say("error", message=f"{type(e).__name__}: {e}")
            sys.exit(1)
        return
    if args.command == "measure":
        try:
            found = measure(args.stems, args.beats)
            del found["grid"]
            say("measured", **found)
        except Exception as e:
            import traceback
            traceback.print_exc()
            say("error", message=f"The tempo and key couldn't be measured ({type(e).__name__}).")
            sys.exit(1)
        return
    if args.command == "fetch-midi":
        try:
            fetch_midi(args.models)
        except Exception as e:
            import traceback
            traceback.print_exc()
            say("error", message=MIDI_HELP.get(type(e).__name__, f"MuScriptor's model couldn't be downloaded ({type(e).__name__})."))
            sys.exit(1)
        return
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
