import sys, time, torch
sys.path.insert(0, "/Users/froehlich/source/DeFormer")
from deformer import load_model
from deformer.model import layers, blocks
ckpt, dev = sys.argv[1], sys.argv[2]
half = len(sys.argv) > 3 and sys.argv[3] == "half"
BUDGET = float(sys.argv[4]) if len(sys.argv) > 4 else 1.0   # GB per attention call

# The released forward holds all 12 slots and every frequency row in memory at once (built for 80 GB GPUs).
# Rows and slots are independent in every layer except attention's own sequence, so run them in pieces.
attn_orig = layers.JointAttention.forward
def attn_chunked(self, x, ids):
    L = x.shape[1]
    rows = max(1, int(BUDGET * 1e9 / (self.num_heads * L * L * x.element_size() * 2)))
    if x.shape[0] <= rows: return attn_orig(self, x, ids)
    return torch.cat([attn_orig(self, x[i:i + rows], ids) for i in range(0, x.shape[0], rows)])
layers.JointAttention.forward = attn_chunked

mlp_orig = layers.ResidualMLP.forward
def mlp_chunked(self, x):
    n = x.shape[0] if x.dim() == 3 else x.shape[1]
    step = max(1, n // 12)
    if x.dim() == 3: return torch.cat([mlp_orig(self, x[i:i + step]) for i in range(0, n, step)])
    return torch.cat([mlp_orig(self, x[:, i:i + step]) for i in range(0, n, step)], dim=1)
layers.ResidualMLP.forward = mlp_chunked

@torch.no_grad()
def separate_window(m, mix):
    """mix [1, C, L] -> stems [K, C, L]; decodes one slot at a time."""
    L = mix.shape[-1]
    spec = m._stft(torch.nn.functional.pad(mix, (0, m.cfg.stft_padding())))
    with torch.autocast(mix.device.type, dtype=torch.float16, enabled=half):
        latent, levels = m._encode(spec)
        slots = m.bottleneck(latent)                       # [1, K, Fr, T, C]
        out = []
        for k in range(m.n_slots):
            x = slots[:, k].permute(0, 3, 1, 2)
            for fusion, up, (skip, sizes, sizes_in) in zip(m.fusions, m.upsamplers, reversed(levels)):
                x = fusion(x, skip)
                x = up.slots[k](x, sizes, sizes_in) if isinstance(up, blocks.PerSlotReadout) else up(x, sizes, sizes_in)
            out.append(x.float())
    return m._istft(torch.cat(out), 1)[0, ..., :L]

if __name__ == "__main__":
    m = load_model(ckpt, dev)
    x = torch.randn(1, 2, m.cfg.segment_samples, device=dev) * 0.1
    for i in range(3):
        t = time.time(); y = separate_window(m, x).cpu()
        print(f"{dev} half={half} budget={BUDGET} window {i}: {time.time()-t:.2f}s finite={bool(torch.isfinite(y).all())}", flush=True)
    if dev == "mps": print("mps GB", round(torch.mps.driver_allocated_memory()/1e9, 2), flush=True)
    if len(sys.argv) > 5:   # compare with the released forward on CPU for the same input
        ref = torch.load(sys.argv[5]); print("max abs diff vs reference", float((y - ref).abs().max()), "ref peak", float(ref.abs().max()))
