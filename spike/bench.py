import sys, time, torch
sys.path.insert(0, "/Users/froehlich/source/DeFormer")
from deformer import load_model
ckpt, dev = sys.argv[1], sys.argv[2]
t = time.time(); m = load_model(ckpt, dev); print(f"load {time.time()-t:.1f}s", flush=True)
x = torch.randn(1, 2, m.cfg.segment_samples, device=dev) * 0.1
with torch.no_grad():
    for i in range(4):
        t = time.time(); y = m(x)
        if dev == "mps": torch.mps.synchronize()
        y = y.cpu(); print(f"{dev} window {i}: {time.time()-t:.2f}s for 4.0s audio, out {tuple(y.shape)}", flush=True)
if dev == "mps": print("mps mem GB", round(torch.mps.driver_allocated_memory()/1e9, 2))
