# Deploy and Host Mosquitto on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/mosquitto-server?referralCode=sLjDXb&utm_medium=integration&utm_source=button&utm_campaign=mosquitto)

[Mosquitto](https://github.com/eclipse-mosquitto/mosquitto) is the Eclipse Foundation's open-source MQTT broker: a small, fast message server that connects sensors, microcontrollers, home automation, mobile apps and backend services over publish/subscribe. It speaks MQTT 5.0, 3.1.1 and 3.1, keeps retained messages and offline sessions, and runs in a few megabytes of memory. This template runs the official Eclipse Mosquitto 2.1.4 image on Railway as one service: password sign-in for every client, a TCP proxy for devices, MQTT over WebSockets and Mosquitto's own dashboard on the HTTPS domain, and sessions and retained messages on a persistent volume.

## About Hosting Mosquitto

Deploy and wait for the green check. The service's Variables tab then holds the login (`MQTT_USERNAME`, default `mqtt`, and a generated 32-character `MQTT_PASSWORD`) and three ready-made connection URLs with it inside:

- **`MQTT_URL`**, for other services in the same Railway project: `mqtt://mqtt:PASSWORD@mosquitto.railway.internal:1883`. Reference it from another service as `${{Mosquitto.MQTT_URL}}`. This traffic stays on Railway's private network.
- **`MQTT_WSS_URL`**, for browsers and clients outside Railway: `wss://your-app.up.railway.app/mqtt`, encrypted by Railway's HTTPS edge. MQTT.js, Paho (Python, Java, Go, C), MQTTX and Node-RED all connect to `wss://` URLs.
- **`MQTT_PUBLIC_URL`**, the TCP proxy (`mqtt://mqtt:PASSWORD@xxx.proxy.rlwy.net:PORT`), for devices that only speak plain MQTT: ESP32 and ESP8266 firmware, Tasmota, Shelly, Zigbee2MQTT, Home Assistant. It isn't encrypted, so prefer the WebSocket URL across the internet where the device supports it.

Try it with the Mosquitto clients:

```
mosquitto_sub -L "$MQTT_PUBLIC_URL/sensors/#" -v
mosquitto_pub -L "$MQTT_PUBLIC_URL/sensors/kitchen" -m 21.5 -r
```

**The dashboard:** open the service's URL in a browser and sign in with the same username and password. Mosquitto 2.1's built-in dashboard shows connected clients, message and byte counters, retained messages, memory use and every listener.

**Logins for devices:** set `MQTT_EXTRA_USERS` to `user:password` pairs separated by commas (`sensor1:longpassword1,sensor2:longpassword2`) and redeploy. Every login can publish and subscribe to every topic; for per-user topic rules see "Your own settings" below.

**Your data lives on the volume at `/mosquitto/data`:** retained messages, persistent sessions (clients connecting with clean session off) and their queued QoS 1 and 2 messages. They are saved every 60 seconds and when the service stops, so redeploys, restarts and upgrades keep them.

**Rotating the password:** change `MQTT_PASSWORD` and redeploy. The old password stops working, the connection URLs follow the new one, and services referencing `${{Mosquitto.MQTT_URL}}` pick it up on their next deploy.

**Your own settings:** put `.conf` files in `/mosquitto/data/conf.d/` (for example with `railway ssh`) and redeploy; they are added to the generated config. Use this for bridges to other brokers, an ACL file (`global_plugin /usr/lib/mosquitto_acl_file.so` with `plugin_opt_acl_file /mosquitto/data/acl`; the dashboard checks the same rules, so keep `topic read #` for the login you view it with), `max_packet_size` or `persistent_client_expiration`. Files on the volume are handed to the broker's user at every boot; `chmod 600` an ACL or password file to silence the broker's permissions warning. If a file has a mistake, the service shows a "Mosquitto is not running" page and the deploy logs name the line.

## Common Use Cases

- A broker for home automation: Home Assistant, Zigbee2MQTT, ESPHome, Tasmota and Shelly devices
- IoT telemetry from sensors and microcontrollers, with retained "last known value" topics
- Real-time updates to web and mobile apps over MQTT on WebSockets
- Device command and control, with queued messages for devices that sleep or drop offline
- An event bus between services on Railway, next to Node-RED, InfluxDB or Grafana

## Dependencies for Mosquitto Hosting

- None. One service with one volume.

### Deployment Dependencies

- [Eclipse Mosquitto on GitHub](https://github.com/eclipse-mosquitto/mosquitto)
- [Mosquitto documentation](https://mosquitto.org/documentation/) and the [mosquitto.conf reference](https://mosquitto.org/man/mosquitto-conf-5.html)
- [Template source](https://github.com/two-workspaces/mosquitto)

### Implementation Details

- **Ports:** MQTT on 1883 (private network and the TCP proxy, IPv4 and IPv6). The HTTPS domain goes to nginx on 8080, which sends WebSocket upgrades (any path, `/mqtt` by convention) to the broker's WebSocket listener and everything else to the dashboard. `/healthz` answers once the broker is listening.
- **Authentication:** anonymous access is off on every listener, the dashboard included. Passwords are hashed into a password file at every boot from the variables; nothing in plain text is stored on the volume. A login that is malformed (a username with spaces or a colon, a password under 8 characters) stops the start with a notice instead of opening the broker.
- **Memory:** the broker's heap (`memory_limit`) is capped at a little under half of the service's memory limit (about 190 MB of stored messages on a 0.5 GB service, 420 MB on 1 GB), because saving the data to the volume takes about as much again. When the cap is reached, the publish that would cross it is refused and that client disconnected, instead of the service being killed. Idle, the service uses about 15 MB; with a lot of retained data, Railway's memory graph also counts the saved file in the page cache.
- **Never crash-looping:** a bad variable or a broken file in `conf.d` shows a "Mosquitto is not running" page and the deploy logs say what to fix. If the broker stops within a minute of starting the same page appears; later exits restart the service.
- **Image:** upstream's official `eclipse-mosquitto:2.1.4-alpine`, pinned, plus nginx from Alpine and a small entrypoint.
- Eclipse Mosquitto is a trademark of the Eclipse Foundation; this template is a community deployment of the unmodified upstream image and is not affiliated with or endorsed by the Eclipse Foundation. Mosquitto is dual-licensed under EPL-2.0 and EDL-1.0 (BSD-3-Clause); the template's own files are MIT.

## Why Deploy Mosquitto on Railway?

Railway is a singular platform to deploy your infrastructure stack. Railway will host your infrastructure so you don't have to deal with configuration, while allowing you to vertically and horizontally scale it.

By deploying Mosquitto on Railway, you are one step closer to supporting a complete full-stack application with minimal burden. Host your servers, databases, AI agents, and more on Railway.
