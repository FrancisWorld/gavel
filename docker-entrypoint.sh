#!/bin/sh
# Applies pending migrations, then hands over to the release (PID 1 stays the VM so
# SIGTERM triggers a graceful shutdown of the endpoint and auction processes).
set -eu

/app/bin/gavel eval "Gavel.Release.migrate()"
exec "$@"
