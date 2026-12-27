# Development

## Server

Requires Node.js 20 or newer.

```sh
cd server
npm test
npm start
```

The local API binds to 127.0.0.1:8787 by default.

## iOS core

Requires Swift 5.9 or newer; iOS deployment target is 16.0.

```sh
swift test --package-path ios
```

The first milestone is deliberately framework-light so domain behavior can be tested before introducing UI or audio-engine dependencies.
