import sys, time, torch
sys.argv = ["x", "models/deformer_s.pt", "mps", "half", "0.1"]
import bench3 as b
from deformer import load_model
from deformer.model import blocks
m = load_model("models/deformer_s.pt", "mps")
x = torch.randn(1, 2, m.cfg.segment_samples, device="mps") * 0.1
def tick(label, t0):
    torch.mps.synchronize(); print(f"{label}: {time.time()-t0:.1f}s", flush=True); return time.time()
with torch.no_grad():
  for rep in range(2):
    t = time.time()
    spec = m._stft(torch.nn.functional.pad(x, (0, m.cfg.stft_padding()))); t = tick("stft", t)
    with torch.autocast("mps", dtype=torch.float16):
        latent, levels = m._encode(spec); t = tick("encode", t)
        print([tuple(l[0].shape) for l in levels], tuple(latent.shape))
        bn = m.bottleneck
        B, C, Fr, T = latent.shape
        h = bn.expand(latent.permute(0, 2, 3, 1)).view(B, Fr, T, bn.n_slots, bn.width).permute(0, 3, 1, 2, 4) + bn.embed
        t = tick("expand", t)
        blk = bn.blocks[0]
        K = bn.n_slots
        hh = blk.time_attn(h.permute(0, 2, 1, 3, 4).reshape(B * Fr, K * T, -1)); t = tick("one time_attn", t)
        h2 = hh.view(B, Fr, K, T, -1).permute(0, 2, 1, 3, 4)
        hh = blk.freq_attn(h2.permute(0, 3, 1, 2, 4).reshape(B * T, K * Fr, -1)); t = tick("one freq_attn", t)
        h3 = blk.mlp(hh.view(B, T, K, Fr, -1).permute(0, 2, 3, 1, 4)); t = tick("one mlp", t)
        slots = bn.contract(h3) * bn.affine_scale + bn.affine_shift; t = tick("contract", t)
        xk = slots[:, 0].permute(0, 3, 1, 2)
        for i, (fusion, up, (skip, sizes, sizes_in)) in enumerate(zip(m.fusions, m.upsamplers, reversed(levels))):
            xk = fusion(xk, skip); t = tick(f"slot0 fusion{i}", t)
            xk = up.slots[0](xk, sizes, sizes_in) if isinstance(up, blocks.PerSlotReadout) else up(xk, sizes, sizes_in); t = tick(f"slot0 up{i}", t)
