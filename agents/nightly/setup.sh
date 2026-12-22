#!/bin/bash
# The cloud environment's setup script: installs the Linux `bureau`. It runs as root before Claude starts, and without the
# environment's variables, so the release and its checksum are written here. Paste it in with both filled in.
set -euo pipefail
VERSION=cli-v0.0.0    # the release to install
SHA256=               # of bureau-linux-x86_64 in that release's SHA256SUMS

apt-get update -qq && apt-get install -y -qq --no-install-recommends ca-certificates tzdata
curl -fsSLo /tmp/bureau "https://github.com/stephenmhoc/bureau/releases/download/$VERSION/bureau-linux-x86_64"
echo "$SHA256  /tmp/bureau" | sha256sum -c -
install -m 755 /tmp/bureau /usr/local/bin/bureau
rm /tmp/bureau
bureau --help > /dev/null
