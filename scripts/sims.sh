# Sourced by the test scripts. `sims <device type>...` prints a simulator's name for each, one per line.
# Where there's `simlease`, which keeps sessions that share a Mac off each other's simulators, they're this session's own, booted,
# and with ERASE=1 wiped first. Without it they're the simulators Xcode comes with, by the same names, as they are.
sims() { if command -v simlease >/dev/null; then simlease get "$@" --name --wait 600 ${ERASE:+--erase}; else printf '%s\n' "$@"; fi; }
