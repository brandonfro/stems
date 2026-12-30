#!/bin/bash
# Builds a copy of Stems for another Mac: dist/Stems <version>.zip. Needs Apple silicon and macOS 27 there, and nothing else.
# Everything is inside, so the zip is about 1.1 GB.
# Name projects in ~/Music/Stems ("song" or "song/option") to put them inside:
#   ./package.sh "Bobbi Humphrey - My Little Girl"
set -euo pipefail
cd "$(dirname "$0")"
extras=app/Extras library="$HOME/Music/Stems"
rm -rf "$extras"; mkdir -p "$extras/Baked"
for project in "$@"; do
    [ -d "$library/$project" ] || { echo "No project called $project in $library"; exit 1; }
    mkdir -p "$(dirname "$extras/Baked/$project")"
    ditto "$library/$project" "$extras/Baked/$project"
done
find "$extras/Baked" -name .DS_Store -delete
# Drops the path each song came from, of no use on another Mac, and notes how it was made if it doesn't say yet.
uv run --no-project --quiet python - "$extras/Baked" <<'PY'
import json, sys
from pathlib import Path
sys.path.insert(0, "engine")
from stems_engine import OPTIONS
for file in Path(sys.argv[1]).rglob("project.json"):
    project = json.loads(file.read_text())
    project.pop("source", None)
    option = next((o for o in OPTIONS if o["name"] == file.parent.name), None)
    if option and not project.get("made"):
        project["made"] = {"option": option["id"], "model": option["modelName"], "overlap": option["overlap"]}
    print(file.parent.parent.name, "|", file.parent.name, "|", project.get("made"))
    file.write_text(json.dumps(project, indent=2, sort_keys=True))
PY
./prepare.sh
(cd app && xcodegen generate -q && xcodebuild -project Stems.xcodeproj -scheme Stems -configuration Release -derivedDataPath build -allowProvisioningUpdates build | grep -E 'error:|\*\* BUILD')
app=app/build/Build/Products/Release/Stems.app
codesign --verify --deep --strict "$app"
mkdir -p dist
zip="dist/Stems $(defaults read "$PWD/$app/Contents/Info" CFBundleShortVersionString).zip"
rm -f "$zip"; ditto -c -k --keepParent "$app" "$zip"
echo "$zip"
