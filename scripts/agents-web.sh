#!/usr/bin/env bash
# The address for agents that run in someone's cloud and can only call a public MCP server (docs/ARCHITECTURE.md,
# "Plain /mcp"): bureau-server's own port for them, made public by Tailscale Funnel. Run it as `scripts/deploy.sh agents-web`.
#
#   setup [--public-port 443|8443|10000] [--local-port N]   once: checks that both ports are free, puts three lines in the
#             host's .env, restarts the server, opens the Funnel for that port, and checks from outside that only /mcp
#             and signing in for it answer. Again: puts right whatever isn't. It lets nobody in: that's the switch in Settings › Agents, off at first
#   tunnel    after setup: leads the same paths of the server's own name ($BUREAU_URL) through its Cloudflare Tunnel too, and has
#             Settings show that address. The Funnel's goes on working for agents that have it. Cloudflare can read what
#             agents do there, which isn't sealed. `tunnel off` takes it back
#   remove    closes the Funnel for that port, takes the lines out again and restarts the server
#   status    what's set up, whether the switch is on, and the check from outside
#
# It never prints the Funnel's address, which names the tailnet: Settings shows it. It changes no other Funnel or Serve port.
# Before the first time, in Tailscale's admin console: MagicDNS and HTTPS certificates on, and the `funnel` node
# attribute for the machine. A certificate makes the machine's name public, in the certificate transparency logs.
set -euo pipefail

HOST=${BUREAU_HOST:-docker-server}
DIR=${BUREAU_DIR:-/opt/bureau}
FILES=docker-compose.yml:docker-compose.agents.yml
OWN=${BUREAU_URL:-https://bureau.merimerimeri.com}
OWN=${OWN%/}
TUNNEL_ID=${BUREAU_TUNNEL_ID:-8396498d-b7ab-4656-b9db-9019b4c7afc0}
cd "$(dirname "$0")/.."

fail() { echo "$*" >&2; exit 1; }
# Tailscale's own messages have the address in them.
private() { sed -E 's/[A-Za-z0-9.-]+\.ts\.net/<machine>.<tailnet>.ts.net/g'; }
remote() { ssh "$HOST" "cd '$DIR' || exit 1; $1"; }

# The value of a name in the host's .env, or nothing.
setting() { remote "if [ -f .env ]; then sed -n 's/^$1=//p' .env | tail -1; fi" </dev/null; }

# The host's own name on the tailnet, without the last dot. It needs certificates to be on.
machine() {
  ssh "$HOST" "tailscale status --json" </dev/null | python3 -c '
import json, sys
s = json.load(sys.stdin)
if s.get("BackendState") != "Running": sys.exit("Tailscale is not running on the host")
name = (s.get("Self") or {}).get("DNSName", "").rstrip(".")
if not name or name not in (s.get("CertDomains") or []): sys.exit("turn on MagicDNS and HTTPS certificates in the Tailscale admin console first")
print(name)'
}

# What Tailscale serves on a public port: `free`, `ours` (just our local port, public), `private` (the same, but not
# public) or `taken`.
funnel_state() {
  ssh "$HOST" "tailscale serve status --json" </dev/null | python3 -c '
import json, sys
port, target = sys.argv[1], "http://127.0.0.1:" + sys.argv[2]
top = json.load(sys.stdin) or {}
found = []
# A command left running in a terminal, and a service, have a configuration of their own.
for where, c in [("own", top)] + [("other", x) for k in ("Foreground", "Services") for x in (top.get(k) or {}).values()]:
    web = [(k, v) for k, v in (c.get("Web") or {}).items() if k.rsplit(":", 1)[-1] == port]
    if port not in (c.get("TCP") or {}) and not web: continue
    mine = where == "own" and len(web) == 1 and web[0][1].get("Handlers") == {"/": {"Proxy": target}}
    found.append(("ours" if (c.get("AllowFunnel") or {}).get(web[0][0]) else "private") if mine else "taken")
print("free" if not found else found[0] if len(found) == 1 else "taken")' "$1" "$2"
}

# Whether anything on the host but Tailscale listens on a port where the tailnet or the internet could reach it.
listening() {
  local all
  all=$(ssh "$HOST" "ss -ltnpH 'sport = :$1'" </dev/null) || fail "couldn't see what listens on port $1"
  awk 'NF && $4 !~ /^(127\.|\[::1\])/ && $0 !~ /"tailscaled"/ { found = 1 } END { exit !found }' <<< "$all"
}

# A body and then a status, as `curl -w '\n%{http_code}'` prints them, in a word: the status, or `off` when it's the server
# saying that it's off in Settings. A 503 from anything else isn't that.
word() { python3 -c '
import sys
body, _, code = sys.stdin.read().rpartition("\n")
print("off" if code == "503" and "\"error\":\"off\"" in body else code)'; }

# What the server's own port answers, on the host: 405 to GET /mcp when agents may come in, or `off`.
local_answer() { { ssh "$HOST" "curl -s -m 5 -w '\n%{http_code}' http://127.0.0.1:$1$2" </dev/null || true; } | word; }

wait_local() {
  for _ in {1..20}; do
    [[ $(local_answer "$1" /mcp) =~ ^(405|off)$ ]] && return
    sleep 2
  done
  return 1
}

restart() { remote "docker compose up -d --no-deps server" </dev/null 2>&1 | private; }

# Writes the .env again without our lines, then with the ones given, whole or not at all. It keeps its owner and mode.
write_env() {
  local line add=""
  for line in "$@"; do add+="echo '$line' >> .env.new; "; done
  remote "set -e; touch .env; cp -p .env .env.new
    sed '/^BUREAU_AGENTS_PORT=/d; /^BUREAU_AGENTS_URL=/d; /^BUREAU_AGENTS_ALSO_URL=/d; /^COMPOSE_FILE=$FILES\$/d' .env > .env.new
    if [ -n \"\$(tail -c 1 .env.new)\" ]; then echo >> .env.new; fi
    ${add}mv .env.new .env" </dev/null
}

# From outside: this Mac is on the tailnet, where the name leads straight to the machine, so it asks public DNS for the
# address the internet uses and goes in through that. Says what each path answered, never where.
check_outside() {
  local name=$1 port=$2 lport=$3 ip="" tries=${4:-1} ready
  command -v dig >/dev/null || fail "dig is needed for the check from outside"
  while :; do
    # Each time: it may be turned on or off meanwhile.
    ready=$(local_answer "$lport" /mcp)
    [[ $ready =~ ^(405|off)$ ]] || { echo "outside: not checked, since the server itself doesn't answer"; return 1; }
    ip=$(dig +short +time=5 +tries=1 A "$name" @1.1.1.1 | grep -E '^[0-9.]+$' | head -1 || true)
    # A tailnet address (100.64.0.0/10) isn't the way in from outside.
    if [[ $ip =~ ^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\. ]]; then ip=""; fi
    if [[ -n $ip && $(ask GET /mcp) == "$ready" ]]; then break; fi
    tries=$((tries - 1))
    if (( tries <= 0 )); then
      if [[ -z $ip ]]; then echo "outside: public DNS doesn't have the address yet, which can take 10 minutes"
      else echo "outside: /mcp doesn't answer as it should ($(ask GET /mcp), not $ready)"; fi
      return 1
    fi
    sleep "${BUREAU_CHECK_PAUSE:-10}"
  done
  paths <<'PATHS' || return 1
404 GET /healthz
404 GET /key-config
404 POST /x
PATHS
  if [[ $ready == 405 ]]; then echo "outside: only /mcp and signing in for it answer, and not without a key or a code"; else echo "outside: it reaches the server, which lets nobody in"; fi
}
ask() {
  { curl -s -m 15 -w '\n%{http_code}' -X "$1" ${ip:+--resolve "$name:$port:$ip"} -H 'Content-Type: application/json' "https://$name:$port$2" </dev/null || true; } | word
}

# Asks for what every address has to answer, and then for what's on stdin. Says what each path answered, if it's wrong.
paths() {
  local want method path got bad=0
  while read -r want method path; do
    # Off, nothing is looked at, so everything that leads to that port is told the same.
    [[ $ready == 405 || ( -z $ip && $want =~ ^(404|415)$ ) ]] || want=off
    got=$(ask "$method" "$path")
    if [[ $got != "$want" ]]; then echo "outside: $method $path answered $got, not $want"; bad=1; fi
  done < <(echo "$SHARED"; cat)
  return $bad
}
SHARED=$(cat <<'PATHS'
405 GET /mcp
401 POST /mcp
404 GET /
404 POST /v1/sync/pull
404 GET /mac/nothing.xml
200 GET /.well-known/oauth-protected-resource
200 GET /.well-known/oauth-protected-resource/mcp
200 GET /.well-known/oauth-authorization-server
400 GET /authorize
405 GET /token
405 GET /register
PATHS
)

# The same through the tunnel, where the sealed port answers everything else. A new route takes some seconds to get to Cloudflare.
check_tunnel() {
  local name=${OWN#https://} port=443 ip="" ready tries=${1:-1}
  ready=$(local_answer "$LOCAL" /mcp)
  [[ $ready =~ ^(405|off)$ ]] || { echo "tunnel: not checked, since the server itself doesn't answer"; return 1; }
  until [[ $(ask GET /mcp) == "$ready" ]]; do
    tries=$((tries - 1))
    (( tries > 0 )) || { echo "tunnel: /mcp doesn't answer as it should ($(ask GET /mcp), not $ready)"; return 1; }
    sleep 3
  done
  paths <<< "415 POST /x" || return 1
  echo "tunnel: $OWN/mcp answers, and signing in for it"
}

# Gives the tunnel's settings our rule (`on`) or takes it out (`off`), and leaves the others as they are. It has to come before
# the one for the whole name. With `try` after it, it only sees whether that would work.
route() {
  local now new
  command -v cf >/dev/null || fail "the cf CLI is needed to change the tunnel"
  now=$(cf tunnels config get "$TUNNEL_ID") || fail "couldn't read the tunnel's settings, so they weren't changed"
  new=$(python3 -c '
import json, sys
config, name = json.load(sys.stdin)["config"], sys.argv[1]
before = json.dumps(config)
rules = [r for r in config["ingress"] if r["service"] != "http://bureau-server:8081"]
if sys.argv[2] == "on":
    at = next(i for i, r in enumerate(rules) if r.get("hostname") == name)
    rules.insert(at, {"hostname": name, "service": "http://bureau-server:8081", "originRequest": {"connectTimeout": 10},
                      "path": "^/(mcp|authorize|token|register|\\.well-known/oauth-(protected-resource(/mcp)?|authorization-server))$"})
config["ingress"] = rules
if json.dumps(config) != before: print(json.dumps({"config": config}))' "${OWN#https://}" "$1" <<< "$now") || fail "the tunnel has no rule for $OWN, so nothing was changed"
  [[ -z $new || ${2:-} == try ]] || cf tunnels config update "$TUNNEL_ID" --body "$new" >/dev/null || fail "Cloudflare didn't take the tunnel's new settings"
}

tunnel_undo() {
  echo "$1, so it's undone. Is this version deployed? scripts/deploy.sh up" >&2
  scripts/agents-web.sh tunnel off || echo "and undoing it failed too. Run: scripts/deploy.sh agents-web tunnel off" >&2
  exit 1
}

tunnel() {
  local funnel left=0
  current
  [[ -n $PUBLIC && -n $LOCAL ]] || fail "set the port up first: scripts/deploy.sh agents-web setup"
  funnel=$FUNNEL
  case ${1:-on} in
    on)
      (route on try) || exit 1
      scp -q deploy/docker-compose.agents.yml "$HOST:$DIR/docker-compose.agents.yml"
      # The server first, so nobody is ever told of an address that isn't this one.
      if [[ $(setting BUREAU_AGENTS_URL) != "$OWN/mcp" ]]; then
        write_env "COMPOSE_FILE=$FILES" "BUREAU_AGENTS_PORT=$LOCAL" "BUREAU_AGENTS_URL=$OWN/mcp" "BUREAU_AGENTS_ALSO_URL=$funnel"
        if ! restart || ! wait_local "$LOCAL"; then tunnel_undo "the server doesn't answer"; fi
      fi
      (route on) || tunnel_undo "the tunnel wasn't changed"
      check_tunnel 20 || tunnel_undo "the check through the tunnel failed" ;;
    off)
      (route off) || left=1
      if [[ $(setting BUREAU_AGENTS_URL) != "$funnel" ]]; then
        write_env "COMPOSE_FILE=$FILES" "BUREAU_AGENTS_PORT=$LOCAL" "BUREAU_AGENTS_URL=$funnel"
        restart
      fi
      (( ! left )) || fail "Settings shows the Funnel's address again, but the tunnel still leads there"
      echo "the tunnel no longer leads there" ;;
    *) fail "tunnel, or tunnel off" ;;
  esac
}

# The Funnel's address and its public port, and the local one. Nothing if it's off. With the tunnel, Settings shows another.
current() {
  local url
  url=$(setting BUREAU_AGENTS_ALSO_URL)
  [[ -n $url ]] || url=$(setting BUREAU_AGENTS_URL)
  FUNNEL=$url
  LOCAL=$(setting BUREAU_AGENTS_PORT)
  PUBLIC=""
  if [[ $url =~ ^https://[^/]+:([0-9]+)(/|$) ]]; then PUBLIC=${BASH_REMATCH[1]}; elif [[ -n $url ]]; then PUBLIC=443; fi
}

setup() {
  local public="" lport="" name state files url used
  while (( $# )); do
    case $1 in
      --public-port) public=${2:?--public-port needs a port}; shift 2 ;;
      --local-port) lport=${2:?--local-port needs a port}; shift 2 ;;
      *) fail "unknown option $1" ;;
    esac
  done
  current
  public=${public:-${PUBLIC:-443}} lport=${lport:-${LOCAL:-8790}}
  [[ $public =~ ^(443|8443|10000)$ ]] || fail "Funnel only has the ports 443, 8443 and 10000"
  [[ $lport =~ ^[1-9][0-9]{3,4}$ ]] && (( lport >= 1024 && lport <= 65535 && lport != public )) || fail "the local port must be 1024–65535, and not the public one"
  if [[ -n $PUBLIC && -n $LOCAL && ( $PUBLIC != "$public" || $LOCAL != "$lport" ) ]]; then fail "it's set up with other ports; remove it first"; fi
  [[ $public == 443 ]] || echo "claude.ai asks for a server on port 443, so its connectors may not reach $public"

  # Everything that could be in the way, before anything changes.
  remote "test -f docker-compose.yml" </dev/null || fail "the server isn't deployed there; run scripts/deploy.sh up first"
  name=$(machine) || exit 1
  files=$(setting COMPOSE_FILE)
  [[ -z $files || $files == "$FILES" ]] || fail "COMPOSE_FILE in $DIR/.env is already something else; add docker-compose.agents.yml to it by hand"
  state=$(funnel_state "$public" "$lport")
  [[ $state != taken ]] || fail "Tailscale already serves something else on port $public, so nothing was changed. Choose another with --public-port"
  if listening "$public"; then fail "something on the host already listens on port $public, so nothing was changed. Choose another with --public-port"; fi
  if [[ -z $LOCAL ]]; then
    used=$(ssh "$HOST" "ss -ltnH 'sport = :$lport'" </dev/null) || fail "couldn't see what listens on port $lport"
    [[ -z $used ]] || fail "something on the host already uses port $lport, so nothing was changed. Choose another with --local-port"
  fi

  scp -q deploy/docker-compose.agents.yml "$HOST:$DIR/docker-compose.agents.yml"
  url=https://$name/mcp
  [[ $public == 443 ]] || url=https://$name:$public/mcp
  # With the tunnel on, it stays the one that's shown.
  if [[ -n $(setting BUREAU_AGENTS_ALSO_URL) ]]; then write_env "COMPOSE_FILE=$FILES" "BUREAU_AGENTS_PORT=$lport" "BUREAU_AGENTS_URL=$OWN/mcp" "BUREAU_AGENTS_ALSO_URL=$url"
  else write_env "COMPOSE_FILE=$FILES" "BUREAU_AGENTS_PORT=$lport" "BUREAU_AGENTS_URL=$url"; fi
  # A server from before this knows nothing of the port.
  if ! restart || ! wait_local "$lport"; then
    undo
    fail "the server doesn't answer on that port, so it's undone. Is this version deployed? scripts/deploy.sh up"
  fi
  # Without the node attribute it prints a page to visit and waits there.
  if ! ssh "$HOST" "timeout 60 tailscale funnel --bg --yes --https=$public http://127.0.0.1:$lport" </dev/null 2>&1 | private || [[ $(funnel_state "$public" "$lport") != ours ]]; then
    echo "the Funnel didn't open. Does the machine have the funnel node attribute? Undoing it" >&2
    undo
    exit 1
  fi
  echo "set up: port $public is public and leads to the server's port for agents. Settings › Agents turns it on and off"
  check_outside "$name" "$public" "$lport" 12 || fail "it's set up, but the check from outside failed. Look again in a while with: scripts/deploy.sh agents-web status. Or undo it: scripts/deploy.sh agents-web remove"
}

# In a process of its own, or bash would go on past a step of it that failed, and say it's removed.
undo() { scripts/agents-web.sh remove || fail "and undoing it failed too, so it may still be open. Run: scripts/deploy.sh agents-web remove"; }

remove() {
  local files left=0
  current
  # Public first, so it's closed whatever happens next. Without the server's port the tunnel's rule leads nowhere.
  if [[ -n $(setting BUREAU_AGENTS_ALSO_URL) ]]; then (route off) || left=1; fi
  if [[ -n $PUBLIC && -n $LOCAL ]]; then
    case $(funnel_state "$PUBLIC" "$LOCAL") in
      ours|private)
        ssh "$HOST" "tailscale funnel --yes --https=$PUBLIC off" </dev/null 2>&1 | private || true
        if [[ $(funnel_state "$PUBLIC" "$LOCAL") == private ]]; then ssh "$HOST" "tailscale serve --yes --https=$PUBLIC off" </dev/null 2>&1 | private || true; fi
        [[ $(funnel_state "$PUBLIC" "$LOCAL") == free ]] || fail "Tailscale still serves port $PUBLIC; look at: tailscale funnel status" ;;
      free) ;;
      taken) echo "port $PUBLIC serves something else now, so that's left alone" ;;
      *) fail "couldn't see what Tailscale serves, so nothing was changed" ;;
    esac
  fi
  files=$(setting COMPOSE_FILE)
  if [[ -z $PUBLIC$LOCAL && $files != "$FILES" ]]; then echo "not set up"; return; fi
  write_env
  restart
  (( ! left )) || fail "removed, but the tunnel still has its rule, which leads nowhere now; take it out in Cloudflare's dashboard"
  echo "removed"
}

status() {
  local name state
  current
  if [[ -z $PUBLIC$LOCAL ]]; then echo "not set up"; return; fi
  if [[ -z $PUBLIC || -z $LOCAL ]]; then echo "half set up: run setup again, or remove"; return 1; fi
  case $(local_answer "$LOCAL" /mcp) in
    405) echo "server: on, so agents with a key get in (port $LOCAL of the host)" ;;
    off) echo "server: off in Settings › Agents, so nobody gets in (port $LOCAL of the host)" ;;
    *) echo "server: doesn't answer on port $LOCAL of the host" ;;
  esac
  state=$(funnel_state "$PUBLIC" "$LOCAL")
  case $state in
    ours) echo "funnel: port $PUBLIC is public" ;;
    private) echo "funnel: port $PUBLIC is served, but only inside the tailnet" ;;
    free) echo "funnel: port $PUBLIC is closed" ;;
    taken) echo "funnel: port $PUBLIC serves something else" ;;
  esac
  [[ $state == ours ]] || return 1
  name=$(machine) || return 1
  check_outside "$name" "$PUBLIC" "$LOCAL" || return 1
  [[ -z $(setting BUREAU_AGENTS_ALSO_URL) ]] || check_tunnel
}

case "${1:-}" in
  setup) shift; setup "$@" ;;
  tunnel) shift; tunnel "$@" ;;
  remove) remove ;;
  status) status ;;
  *) sed -n '2,16p' "$0"; exit 1 ;;
esac
