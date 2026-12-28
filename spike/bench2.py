import sys, time, torch, torch.nn.functional as F
sys.path.insert(0, "/Users/froehlich/source/DeFormer")
from deformer import load_model
from deformer.model import layers
ckpt, dev, rows = sys.argv[1], sys.argv[2], int(sys.argv[3])
dtype = torch.float16 if len(sys.argv) > 4 and sys.argv[4] == "half" else torch.float32

# Attention over all frequency rows at once needs ~10 GB; the rows are independent, so run them a few at a time.
orig = layers.JointAttention.forward
def chunked(self, x, ids):
    if x.shape[0] <= rows: return orig(self, x, ids)
    return torch.cat([orig(self, x[i:i + rows], ids) for i in range(0, x.shape[0], rows)])
layers.JointAttention.forward = chunked

m = load_model(ckpt, dev); print("latent (Fr,T)", m.cfg.latent_shape(), flush=True)
x = torch.randn(1, 2, m.cfg.segment_samples, device=dev) * 0.1
with torch.no_grad():
    for i in range(3):
        t = time.time()
        with torch.autocast(dev, dtype=dtype, enabled=dtype == torch.float16):
            y = m(x)
        y = y.float().cpu(); print(f"{dev} rows={rows} {dtype} window {i}: {time.time()-t:.2f}s, finite {bool(torch.isfinite(y).all())}", flush=True)
if dev == "mps": print("mps GB", round(torch.mps.driver_allocated_memory()/1e9, 2))
