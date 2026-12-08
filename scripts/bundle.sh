#!/bin/sh
# Kept for Zwei 0.1.0 installers, which build newer tags with this path.
exec sh "$(dirname "$0")/dev" bundle "$@"
