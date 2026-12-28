# EchoNest API deployment

The API is stateless in this milestone. It does not store telemetry, user credentials, or media URLs.

## Docker

```sh
docker build -f server/Dockerfile -t echonest-api server
docker run --rm -p 8787:8787 echonest-api
```

The container binds to `0.0.0.0:$PORT` (default 8787; the Docker health check follows `$PORT`); direct local development binds to `127.0.0.1:8787`. An invalid `PORT` exits immediately with a plain error message, and `SIGTERM` shuts the server down gracefully. Put a TLS reverse proxy or managed HTTPS ingress in front of any public deployment. Do not expose the Node port directly to the public internet without TLS and platform-level request controls.

Configuration is non-secret. Never add provider passwords, signing keys, or user media URLs to environment variables or remote config responses.

## Subsonic credentials

Subsonic credentials belong to the iOS device, not this API. Save them with `SubsonicCredentialStore.save(_:for:)`; construct the adapter with `SubsonicMusicSource.usingStoredCredentials(...)`. The store uses a Keychain generic-password item scoped by the stable server identifier and marks it `AfterFirstUnlockThisDeviceOnly`. Do not copy credentials into UserDefaults, analytics, crash reports, remote config, or server telemetry.

The adapter uses Subsonic's token authentication (MD5(password + salt)); this is protocol compatibility, not a substitute for transport security. Remote servers must use HTTPS. Plain HTTP is accepted only for loopback development hosts.
