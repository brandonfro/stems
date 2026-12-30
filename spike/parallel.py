"""How fast can this Mac run DeFormer, and does doing more at once help?

    parallel.py <model.pt> <audio> <config> [<config> ...] [--rounds 2]

A config is windows,slots,gb: windows per batch, stems decoded together, and gigabytes of attention scores per call.
"1,1,0.1" is what the engine does today. Each prints seconds per window and how far its stems are from the first config's.
To try two at once, start two copies with --at <unix time> so they overlap.
"""
import argparse, time, sys
import soundfile as sf, torch
from deformer import load_model
from deformer.model import blocks, layers

p = argparse.ArgumentParser(); p.add_argument("model"); p.add_argument("audio"); p.add_argument("configs", nargs="+")
p.add_argument("--rounds", type=int, default=2); p.add_argument("--at", type=float, default=0)
a = p.parse_args()
attention, mlp, budget = layers.JointAttention.forward, layers.ResidualMLP.forward, 0.1e9

def attention_in_pieces(self, x, ids):
    n = x.shape[1]; rows = max(1, int(budget / (self.num_heads * n * n * x.element_size() * 2)))
    if x.shape[0] <= rows: return attention(self, x, ids)
    return torch.cat([attention(self, x[i:i + rows], ids) for i in range(0, x.shape[0], rows)])

def mlp_in_pieces(self, x):
    axis = 0 if x.dim() == 3 else 1; n = x.shape[axis]; step = max(1, n // 12)
    return torch.cat([mlp(self, x.narrow(axis, i, min(step, n - i))) for i in range(0, n, step)], dim=axis)

layers.JointAttention.forward, layers.ResidualMLP.forward = attention_in_pieces, mlp_in_pieces
m = load_model(a.model, "mps"); L, K = m.cfg.segment_samples, m.n_slots

@torch.no_grad()
def separate(mix, group):                                    # [B, C, L] -> [B, K, C, L]
    B = mix.shape[0]
    spec = m._stft(torch.nn.functional.pad(mix, (0, m.cfg.stft_padding())))
    with torch.autocast("mps", dtype=torch.float16):
        latent, levels = m._encode(spec)
        slots, out = m.bottleneck(latent), []                # [B, K, Fr, T, C]
        for k in range(0, K, group):
            g = min(group, K - k)
            x = slots[:, k:k + g].permute(0, 1, 4, 2, 3).flatten(0, 1)
            for fusion, up, (skip, sizes, before) in zip(m.fusions, m.upsamplers, reversed(levels)):
                x = fusion(x, skip.repeat_interleave(g, 0))
                if isinstance(up, blocks.PerSlotReadout):
                    each = x.view(B, g, *x.shape[1:])
                    x = torch.stack([up.slots[k + i](each[:, i], sizes, before) for i in range(g)], 1).flatten(0, 1)
                else: x = up(x, sizes, before)
            out.append(m._istft(x.float(), B)[..., :L].cpu())
    return torch.cat(out, 1)

w, _ = sf.read(a.audio, dtype="float32", always_2d=True); w = torch.from_numpy(w.T.copy()); w = w if w.shape[0] == 2 else w[:1].repeat(2, 1)
most = max(int(c.split(",")[0]) for c in a.configs)
w = w.repeat(1, 1 + most * L // w.shape[1]); windows = torch.stack([w[:, i * L // 2:i * L // 2 + L] for i in range(most)])
first = None
while time.time() < a.at: time.sleep(0.05)
for c in a.configs:
    b, g, gb = c.split(","); b, g, budget = int(b), int(g), float(gb) * 1e9
    torch.mps.empty_cache()
    try:
        for r in range(a.rounds):
            t = time.time(); y = separate(windows[:b].to("mps"), g); dt = time.time() - t
            if first is None: first = y[:1]
            print(f"{c:12s} round {r}: {dt / b:7.2f} s/window  memory {torch.mps.driver_allocated_memory() / 1e9:5.1f} GB  "
                  f"difference {20 * torch.log10((y[:1] - first).std() / first.std() + 1e-9):6.1f} dB  ok {bool(torch.isfinite(y).all())}", flush=True)
    except RuntimeError as e: print(f"{c:12s} failed: {str(e)[:120]}", flush=True)
