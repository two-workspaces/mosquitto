# Eclipse Mosquitto's official image (Alpine), pinned; bump the tag to upgrade.
# nginx owns the HTTPS domain: WebSocket upgrades go to the broker's WebSocket listener,
# everything else to Mosquitto 2.1's built-in dashboard, and /healthz answers once the
# broker is listening. The entrypoint writes both configs from variables at every boot.
FROM eclipse-mosquitto:2.1.4-alpine

RUN apk add --no-cache nginx

COPY --chmod=0755 railway-entrypoint.sh /usr/local/bin/railway-entrypoint.sh

ENTRYPOINT ["/usr/local/bin/railway-entrypoint.sh"]
