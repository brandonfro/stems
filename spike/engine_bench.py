"""Times the engine's own window function: engine_bench.py <engine.py folder> <model> <models folder> <audio> [--windows 4] [--device mps] [--save x.pt] [--ref x.pt] [--at time]"""
import argparse, sys, time
from pathlib import Path
import soundfile as sf, torch
p = argparse.ArgumentParser(); p.add_argument("engine"); p.add_argument("option"); p.add_argument("models"); p.add_argument("audio")
p.add_argument("--windows", type=int, default=4); p.add_argument("--device", default="mps"); p.add_argument("--save"); p.add_argument("--ref"); p.add_argument("--at", type=float, default=0)
a = p.parse_args(); sys.path.insert(0, a.engine); import stems_engine as e
separate, L, rate, names = e.load(next(o for o in e.OPTIONS if o["id"] == a.option), Path(a.models), a.device)
w, _ = sf.read(a.audio, dtype="float32", always_2d=True); w = torch.from_numpy(w.T.copy())
out, times = [], []
while time.time() < a.at: time.sleep(0.05)
for i in range(a.windows):
    s = i * L // 2; t = time.time(); y = separate(w[None, :, s:s + L].to(a.device)).float().cpu(); times.append(time.time() - t); out.append(y)
    print(f"  {a.device} window {i}: {times[-1]:.2f}s", flush=True)
out = torch.stack(out); print(f"{a.engine} {a.device}: median {sorted(times)[len(times) // 2]:.2f} s/window, finite {bool(torch.isfinite(out).all())}", end="")
if a.device == "mps": print(f", memory {torch.mps.driver_allocated_memory() / 1e9:.1f} GB", end="")
if a.ref:
    r = torch.load(a.ref)[:len(out)]; d = out[:len(r)] - r
    print(f"\n  against {a.ref}: difference {20 * torch.log10(d.std() / r.std()):.1f} dB overall; per stem", " ".join(f"{n} {20 * torch.log10(d[:, k].std() / r[:, k].std().clamp_min(1e-9)):.0f}" for k, n in enumerate(names)), end="")
print()
if a.save: torch.save(out, a.save)
