# Server deployment

The API is stateless in this milestone. It does not store telemetry, user credentials, or media URLs.

## Docker

```sh
docker build -f server/Dockerfile -t soda-commercial-api server
docker run --rm -p 8787:8787 soda-commercial-api
```

The container binds to `0.0.0.0:8787`; direct local development binds to `127.0.0.1:8787`. Put a TLS reverse proxy or managed HTTPS ingress in front of any public deployment. Do not expose the Node port directly to the public internet without TLS and platform-level request controls.

Configuration is non-secret. Never add provider passwords, signing keys, or user media URLs to environment variables or remote config responses.