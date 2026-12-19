#!/bin/sh
# Copy this folder to a Raspberry Pi over SSH, install it there, and restart the service if
# it's set up. Run it from Git Bash on Windows, or any shell on macOS/Linux.
#
#   ./deploy-to-pi.sh you@alibi.local
#
# The code lands in ~/alibi/bridge on the Pi. The local .venv and caches are not copied; the
# Pi gets its own virtual environment the first time (that install takes several minutes on
# a Pi Zero 2 W; later updates are quick).
set -eu

if [ $# -ne 1 ]; then
    echo "usage: $0 user@host   (the user and hostname you set in Raspberry Pi Imager)" >&2
    exit 2
fi
target=$1
here=$(cd "$(dirname "$0")" && pwd)

echo "Copying the bridge to $target:~/alibi/bridge ..."
tar -C "$here" -czf - \
    --exclude=.venv --exclude=__pycache__ --exclude=.pytest_cache --exclude='*.egg-info' . |
    ssh "$target" '
        set -e
        mkdir -p ~/alibi/bridge
        tar -xzf - -C ~/alibi/bridge
        cd ~/alibi/bridge
        [ -d .venv ] || { echo "Creating the virtual environment (first time only) ..."; python3 -m venv .venv; }
        echo "Installing ..."
        .venv/bin/pip install --quiet --disable-pip-version-check -e .
        if systemctl is-enabled --quiet alibi-bridge 2>/dev/null; then
            sudo -n systemctl restart alibi-bridge && echo "Restarted the alibi-bridge service."
        fi
        echo "Done: $(.venv/bin/alibi-bridge --version 2>/dev/null || echo installed)"
    '
