#!/bin/sh
# The stems command. It is the app's own program, started without a window. `stems install` links to this file.
here=$(dirname "$(readlink -f "$0")")
app="$here/../MacOS/Stems"
[ -x "$app" ] || app="$here/../MacOS/Stems Dev"      # a build for working on Stems
exec "$app" --cli "$@"
