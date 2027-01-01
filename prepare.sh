#!/bin/bash
# Gathers what goes inside the app, in app/Bundled: the cleaner, the Python engine with its packages, and the models. Run it
# once before the first build; after that it only redoes what changed. Needs Xcode's tools, uv and an internet connection.
set -euo pipefail
cd "$(dirname "$0")"
bundled=$PWD/app/Bundled work=$PWD/app/build/prepare
mkdir -p "$bundled/engine/models" "$work"
sum() { cat "$@" | shasum -a 256 | cut -c1-16; }

# The cleaner: EasyAudio with a small program around it, on the JUCE version EasyAudio is made with.
juce=51d11a2be6d5c97ccf12b4e5e827006e19f0555a   # 8.0.4
cleaner=$(find cleaner -type f | sort | tr '\n' '\0' | xargs -0 cat | shasum -a 256 | cut -c1-16)
if [ "$(cat "$bundled/easyaudio.from" 2>/dev/null)" != "$cleaner" ]; then
    if [ "$(git -C "$work/JUCE" rev-parse HEAD 2>/dev/null)" != "$juce" ]; then
        rm -rf "$work/JUCE"
        git -c advice.detachedHead=false clone --quiet --depth 1 --branch 8.0.4 https://github.com/juce-framework/JUCE.git "$work/JUCE"
        [ "$(git -C "$work/JUCE" rev-parse HEAD)" = "$juce" ] || { echo "JUCE 8.0.4 isn't the version expected."; exit 1; }
    fi
    cmake() { uvx --quiet --from cmake==4.5.2 cmake "$@"; }
    cmake -S cleaner -B "$work/cleaner" -DJUCE_DIR="$work/JUCE" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 > "$work/cleaner.log"
    cmake --build "$work/cleaner" --target easyaudio -j 6 >> "$work/cleaner.log" 2>&1 || { grep error: "$work/cleaner.log"; exit 1; }
    install -m 755 "$work/cleaner/easyaudio_artefacts/Release/easyaudio" "$bundled/easyaudio"
    echo "$cleaner" > "$bundled/easyaudio.from"
fi

# The engine: a Python that can be moved, with the packages installed straight into it.
python=$bundled/engine/python packages=$(sum engine/requirements.txt)
if [ "$(cat "$bundled/python.from" 2>/dev/null)" != "$packages" ]; then
    rm -rf "$python" "$work/python"
    uv python install --quiet --install-dir "$work/python" --no-bin 3.12
    mv "$work"/python/cpython-3.12.*-macos-aarch64-none "$python"
    uv pip install --quiet --break-system-packages --python "$python/bin/python3.12" -r engine/requirements.txt
    # Commands the packages bring along. Nothing here uses them, and they have this folder's path written in them.
    find "$python/bin" -type f ! -name 'python3*' -delete
    find "$python/bin" -type l ! -exec test -e {} \; -delete      # and the links to them, which would break the app's signature
    sed -i '' "s|$work/python/[^/' ]*|/python|g; s|$python|/python|g" "$python"/lib/python3.12/_sysconfigdata_*.py
    # Compiled now, since nothing can be written inside the app later.
    "$python/bin/python3.12" -m compileall -q -j 0 --invalidation-mode unchecked-hash "$python/lib/python3.12" > /dev/null 2>&1 || true
    echo "$packages" > "$bundled/python.from"
fi

# The models: this Mac's own copies when Stems has downloaded them, checked, or else downloaded.
mine="$HOME/Library/Application Support/Stems/models"
for model in htdemucs htdemucs_6s deformer_s deformer_m; do
    "$python/bin/python3.12" -B - "$model" "$mine" "$bundled/engine/models" <<'PY'
import hashlib, subprocess, sys
from pathlib import Path
sys.path.insert(0, "engine")
from stems_engine import CHECKPOINTS, checkpoint
name, mine, here = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
_, file, sha = CHECKPOINTS[name]
if not (here / file).exists():
    (here / file).parent.mkdir(parents=True, exist_ok=True)
    if (mine / file).exists() and hashlib.file_digest(open(mine / file, "rb"), "sha256").hexdigest().startswith(sha):
        subprocess.run(["cp", "-c", str(mine / file), str(here / file)], check=True)
    else:
        checkpoint(name, here)
PY
done

# MuScriptor, which writes a track's notes as MIDI. Its beat tracker's checkpoint is open to all. Its own weights are only
# given to a Hugging Face account that has accepted their license, so without one the app is built without MIDI export.
"$python/bin/python3.12" -B - "$bundled/engine/models/muscriptor" <<'PY'
import shutil, sys
from pathlib import Path
from huggingface_hub import hf_hub_download
here = Path(sys.argv[1])
here.mkdir(parents=True, exist_ok=True)
try:
    for repo, file in [("MuScriptor/assets", "beat_this-final0.ckpt"), ("MuScriptor/muscriptor-medium", "config.json"),
                       ("MuScriptor/muscriptor-medium", "model.safetensors")]:
        if not (here / file).exists():
            hf_hub_download(repo_id=repo, filename=file, local_dir=here)
except Exception as e:
    print(f"""MuScriptor's model wasn't downloaded ({type(e).__name__}), so this build has no MIDI export. To add it:
  1. Accept the license at https://huggingface.co/MuScriptor/muscriptor-medium (free, granted at once).
  2. Run: uvx hf auth login
  3. Run ./prepare.sh again.""", file=sys.stderr)
finally:
    shutil.rmtree(here / ".cache", ignore_errors=True)      # the downloader's notes, of no use inside the app
PY

echo "$cleaner $packages $(ls "$bundled/engine/models/muscriptor" | tr '\n' ' ')" > "$bundled/stamp"
du -sh "$bundled" | cut -f1
