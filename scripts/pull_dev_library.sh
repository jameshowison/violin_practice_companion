#!/usr/bin/env bash
# Kept for the old habit: the pull is now one step of the sync. This is
#   bash scripts/sync_dev_library.sh <device> --dry-run
# which says what a sync would take from the device and send to it (want
# "0 taken" and "0 item(s) to send" once a device has converged).
exec bash "$(dirname "$0")/sync_dev_library.sh" "${1:?usage: pull_dev_library.sh <device> [--dry-run]}" --dry-run
