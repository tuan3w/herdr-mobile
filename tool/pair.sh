#!/bin/sh
# Pairs the phone with this machine: installs herdr-host if needed, then runs
# `herdr-host pair`, which shows a QR for the app (Machines > + > Scan QR).
#
#   curl -fsSL https://github.com/tuan3w/herdr-mobile/releases/latest/download/pair.sh | sh
#   curl -fsSL .../pair.sh | sh -s -- --port 2222          # sshd on another port
#   curl -fsSL .../pair.sh | sh -s -- --host my-box.lan    # an address to put in the QR
#
# The install is install-host.sh (checksummed, see there); HERDR_HOST_BASE_URL
# points both at a mirror. It needs an SSH server running on this machine.
set -eu

base="${HERDR_HOST_BASE_URL:-https://github.com/tuan3w/herdr-mobile/releases/latest/download}"
if command -v curl >/dev/null 2>&1; then
  curl -fsSL "$base/install-host.sh" | sh >/dev/null
elif command -v wget >/dev/null 2>&1; then
  wget -q "$base/install-host.sh" -O - | sh >/dev/null
else
  echo "herdr-host: needs curl or wget" >&2
  exit 1
fi

# The newest installed build: install-host.sh names each one by its version.
bin=$(ls -t "$HOME"/.herdr-mobile/bin/herdr-host-* 2>/dev/null | head -n 1)
[ -n "$bin" ] || { echo "herdr-host: the install left no herdr-host" >&2; exit 1; }
exec "$bin" pair "$@"
