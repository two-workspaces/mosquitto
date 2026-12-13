#!/bin/sh
# Maps Railway onto Eclipse Mosquitto:
# - MQTT on 1883 for the private network and the TCP proxy, every client signs in
#   (MQTT_USERNAME / MQTT_PASSWORD, plus any MQTT_EXTRA_USERS);
# - nginx on $PORT owns the HTTPS domain: WebSocket upgrades go to the broker's
#   WebSocket listener (wss://), everything else to Mosquitto 2.1's own dashboard, which
#   asks for the same MQTT credentials; /healthz answers once the broker is listening;
# - sessions, subscriptions and retained messages persist on the volume;
# - the broker's heap is capped below the container's memory limit, so a flood is
#   refused instead of the service being killed;
# - *.conf files in $DATA/conf.d are added to the generated config;
# - a bad variable or config, or a broker that stops within 60 s of starting, gives a
#   notice page instead of a crash loop. Later exits pass through so Railway restarts it.
set -u
log() { echo "[railway] $*"; }

DATA=/mosquitto/data
RUN=/tmp/railway
SHARE=/usr/local/share/railway
mkdir -p "$DATA" "$RUN"
rm -rf "$RUN"/*

PORT="${PORT:-8080}"
case "$PORT" in '' | *[!0-9]*) log "PORT=$PORT is not a number, using 8080"; PORT=8080 ;; esac
case "$PORT" in 1883 | 9001 | 9883) log "PORT=$PORT clashes with a broker port, using 8080"; PORT=8080 ;; esac

problems=

# --- nginx: the domain and the healthcheck -------------------------------------------
mkdir -p "$RUN/nginx"
nginx_conf() { # $1 = normal | notice
  {
    [ "$(id -u)" = 0 ] && echo 'user nginx;'
    echo 'worker_processes 1;'
    echo "pid $RUN/nginx/nginx.pid;"
    echo 'error_log stderr warn;'
    echo 'events { worker_connections 4096; }'
    echo 'http {'
    echo '  access_log off;'
    echo '  server_tokens off;'
    echo '  default_type text/html;'
    for t in client_body proxy fastcgi uwsgi scgi; do echo "  ${t}_temp_path $RUN/nginx/$t;"; done
    echo '  map $http_upgrade $mqtt_backend { default 127.0.0.1:9883; ~*websocket 127.0.0.1:9001; }'
    echo '  map $http_upgrade $mqtt_connection { default close; ~*websocket upgrade; }'
    echo '  server {'
    echo "    listen $PORT;"
    echo "    listen [::]:$PORT;"
    echo '    location = /healthz { default_type text/plain; return 200 "ok\n"; }'
    if [ "$1" = normal ]; then
      echo '    location / {'
      echo '      proxy_pass http://$mqtt_backend;'
      echo '      proxy_http_version 1.1;'
      echo '      proxy_set_header Upgrade $http_upgrade;'
      echo '      proxy_set_header Connection $mqtt_connection;'
      echo '      proxy_set_header Host $host;'
      echo '      proxy_buffering off;'
      echo '      proxy_read_timeout 1d;'
      echo '      proxy_send_timeout 1d;'
      echo '    }'
    else
      echo "    root $RUN/notice;"
      echo '    location / { try_files /index.html =404; }'
    fi
    echo '  }'
    echo '}'
  } > "$RUN/nginx/nginx.conf"
}

notice() { # $1 = what went wrong (plain text, shown on the page)
  mkdir -p "$RUN/notice"
  msg=$(printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')
  cat > "$RUN/notice/index.html" <<HTML
<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Mosquitto is not running</title>
<body style="font:16px/1.5 system-ui,sans-serif;max-width:40em;margin:4em auto;padding:0 1em">
<h1>Mosquitto is not running</h1>
<p>$msg</p>
<p>Open this service's <b>Deploy Logs</b> on Railway: the lines starting with "[railway]" and
the broker's own messages above "showing a notice page" say what to fix. Fix the variable (or
your file in <code>/mosquitto/data/conf.d</code>), then redeploy. Retained messages and sessions
on the volume are untouched.</p>
</body>
HTML
  log "showing a notice page until the problem is fixed"
  nginx_conf notice
  exec nginx -c "$RUN/nginx/nginx.conf" -g 'daemon off;'
}

# --- the volume ----------------------------------------------------------------------
if [ "$(id -u)" = 0 ]; then
  # Railway mounts volumes owned by root, and the broker drops to the mosquitto user
  # before it loads plugins and the database: hand it the volume, as upstream's entrypoint does.
  chown -R mosquitto:mosquitto "$DATA" 2>/dev/null || true
fi

# --- users ---------------------------------------------------------------------------
user="${MQTT_USERNAME:-}"
pass="${MQTT_PASSWORD:-}"
valid_user() { case "$1" in '' | *[!A-Za-z0-9._@-]*) return 1 ;; esac; [ ${#1} -le 64 ]; }
if ! valid_user "$user"; then
  problems="${problems}MQTT_USERNAME must be 1 to 64 letters, digits or . _ @ - (no spaces or colons). "
fi
if [ ${#pass} -lt 8 ]; then
  problems="${problems}MQTT_PASSWORD must be at least 8 characters. "
fi

pwfile="$RUN/passwd"
: > "$pwfile"
chmod 600 "$pwfile"
add_user() { # $1 user, $2 password
  if ! mosquitto_passwd -b "$pwfile" "$1" "$2" >/dev/null 2>"$RUN/passwd.err"; then
    problems="${problems}Could not add the MQTT user $1: $(head -c 200 "$RUN/passwd.err"). "
  fi
}
users=" "
if [ -z "$problems" ]; then
  add_user "$user" "$pass"
  users=" $user "
fi
# MQTT_EXTRA_USERS: user:password pairs separated by commas, spaces or new lines.
n=0
set -f  # a * or ? in a password must not expand to file names
for entry in $(printf '%s' "${MQTT_EXTRA_USERS:-}" | tr ',\n\r\t' '    '); do
  n=$((n + 1))
  u=${entry%%:*}
  p=${entry#*:}
  if [ "$u" = "$entry" ] || ! valid_user "$u"; then
    problems="${problems}Entry $n of MQTT_EXTRA_USERS is not user:password with a valid user name. "
  elif [ ${#p} -lt 8 ]; then
    problems="${problems}The password for $u in MQTT_EXTRA_USERS must be at least 8 characters. "
  else
    case "$users" in *" $u "*) problems="${problems}$u appears twice (MQTT_USERNAME / MQTT_EXTRA_USERS). " ;;
      *) users="$users$u "; add_user "$u" "$p" ;;
    esac
  fi
done
set +f
[ "$(id -u)" = 0 ] && chown mosquitto:mosquitto "$RUN" "$pwfile"

# --- memory --------------------------------------------------------------------------
limit=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
case "$limit" in '' | max | *[!0-9]*) limit= ;; esac
heap=
if [ -n "$limit" ]; then
  # Saving the database to the volume (every autosave and at shutdown) takes about as
  # much memory again as the data being saved: at 85% of a 0.5 GB limit a full broker
  # was killed mid-save (2.1.4 on Railway). So the heap gets 45% of what is left after
  # nginx and the rest of the container; the broker itself idles at a few MB.
  heap=$(( (limit - 64 * 1024 * 1024) / 100 * 45 ))
  [ "$heap" -lt $((32 * 1024 * 1024)) ] && heap=$((32 * 1024 * 1024))
fi

# --- the broker config ---------------------------------------------------------------
conf="$RUN/mosquitto.conf"
broker_conf() { # $1 = persistence directory
  echo '# Generated at every boot by railway-entrypoint.sh; add your own settings in'
  echo "# $DATA/conf.d/*.conf instead of editing this file."
  echo 'allow_anonymous false'
  echo "global_plugin /usr/lib/mosquitto_password_file.so"
  echo "plugin_opt_password_file $pwfile"
  echo 'persistence true'
  echo "persistence_location $1"
  echo "autosave_interval ${MQTT_AUTOSAVE_INTERVAL:-60}"
  [ -n "$heap" ] && echo "memory_limit $heap"
  echo 'log_dest stdout'
  echo 'log_type error'
  echo 'log_type warning'
  echo 'log_type notice'
  echo 'log_type information'
  echo 'log_timestamp_format %Y-%m-%dT%H:%M:%S'
  echo ''
  echo '# MQTT: private network and the TCP proxy, IPv4 and IPv6'
  echo 'listener 1883'
  echo 'protocol mqtt'
  echo ''
  echo '# MQTT over WebSockets, reached through nginx on the HTTPS domain'
  echo 'listener 9001 127.0.0.1'
  echo 'protocol websockets'
  echo ''
  echo '# The built-in dashboard and HTTP API, reached through nginx; asks for MQTT credentials'
  echo 'listener 9883 127.0.0.1'
  echo 'protocol http_api'
  echo 'http_dir /usr/share/mosquitto/dashboard'
  if [ -d "$DATA/conf.d" ]; then
    echo ''
    echo "include_dir $DATA/conf.d"
  fi
}
broker_conf "$DATA/" > "$conf"
# mosquitto --test-config saves its empty in-memory database on exit, over the real one
# (2.1.4), so the check runs against a scratch persistence directory.
mkdir -p "$RUN/test-db"
broker_conf "$RUN/test-db/" > "$RUN/test-config.conf"
case "${MQTT_AUTOSAVE_INTERVAL:-60}" in *[!0-9]* | '') problems="${problems}MQTT_AUTOSAVE_INTERVAL must be a number of seconds. " ;; esac
[ "$(id -u)" = 0 ] && chown -R mosquitto:mosquitto "$conf" "$RUN/test-config.conf" "$RUN/test-db"
[ -d "$DATA/conf.d" ] && log "adding your settings from $DATA/conf.d/*.conf"

nginx_conf normal
if ! nginx -t -c "$RUN/nginx/nginx.conf" >"$RUN/nginx-test.log" 2>&1; then
  cat "$RUN/nginx-test.log"
  problems="${problems}nginx rejected its config (see the deploy logs). "
fi

if [ -n "$problems" ]; then
  log "cannot start: $problems"
  notice "$problems"
fi

if ! mosquitto -c "$RUN/test-config.conf" --test-config >"$RUN/test-config.log" 2>&1; then
  cat "$RUN/test-config.log"
  notice "The broker rejected its configuration: $(grep -i -m1 error "$RUN/test-config.log" | head -c 300)"
fi

# --- run -----------------------------------------------------------------------------
log "MQTT users: $(echo $users)"
started=$(date +%s)
mosquitto -c "$conf" &
mpid=$!
npid=
stopping=
trap 'stopping=1; [ -n "$npid" ] && kill -TERM "$npid" 2>/dev/null; kill -TERM "$mpid" 2>/dev/null' TERM INT

# nginx (and so /healthz) starts once the broker is listening on 1883.
while kill -0 "$mpid" 2>/dev/null && [ -z "$stopping" ]; do
  if netstat -ltn 2>/dev/null | grep -q '[:.]1883 '; then
    nginx -c "$RUN/nginx/nginx.conf" -g 'daemon off;' &
    npid=$!
    break
  fi
  sleep 0.5
done

# Wait for whichever stops first.
while :; do
  kill -0 "$mpid" 2>/dev/null || break
  if [ -n "$npid" ] && ! kill -0 "$npid" 2>/dev/null; then
    log "nginx stopped, stopping the broker so Railway restarts the service"
    kill -TERM "$mpid" 2>/dev/null
    wait "$mpid"
    exit 1
  fi
  [ -n "$stopping" ] && break
  sleep 2 &
  wait $! 2>/dev/null
done
wait "$mpid"; rc=$?
while kill -0 "$mpid" 2>/dev/null; do wait "$mpid"; rc=$?; done
if [ -n "$stopping" ]; then
  [ -n "$npid" ] && wait "$npid" 2>/dev/null
  exit "$rc"
fi
oom=$(grep '^oom_kill ' /sys/fs/cgroup/memory.events 2>/dev/null | cut -d' ' -f2)
if [ "$rc" = 137 ] || [ "${oom:-0}" != 0 ]; then
  log "the broker was killed (exit code $rc, out-of-memory kills in this container: ${oom:-unknown}); give the service more memory or keep less retained data"
else
  log "the broker exited with code $rc"
fi
[ -n "$npid" ] && kill -TERM "$npid" 2>/dev/null && wait "$npid" 2>/dev/null
if [ $(( $(date +%s) - started )) -lt 60 ]; then
  notice "The broker stopped right after starting (exit code $rc)."
fi
exit "$rc"
