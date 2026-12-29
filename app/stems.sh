#!/bin/sh
# The stems command. It is the app's own program, started without a window. `stems install` links to this file.
here=$(dirname "$(readlink -f "$0")")
exec "$here/../MacOS/Stems" --cli "$@"
