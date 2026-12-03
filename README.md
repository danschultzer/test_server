# TestServer

[![hex.pm](https://img.shields.io/hexpm/v/test_server.svg)](https://hex.pm/packages/test_server)
[![GitHub CI](https://github.com/danschultzer/test_server/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/danschultzer/test_server/actions?query=workflow%3ACI)

<!-- MDOC !-->

No fuzz ExUnit test server to mock third party services.

## Protocols

- [`TestServer.HTTP`](lib/test_server/http/README.md) - HTTP/1, HTTP/2, and WebSocket.
- [`TestServer.SSH`](lib/test_server/ssh/README.md) - SSH exec, shell, and subsystems.
- [`TestServer.TCP`](lib/test_server/tcp/README.md) - TCP socket endpoints.
- [`TestServer.UDP`](lib/test_server/udp/README.md) - UDP datagram endpoints.

TLS and DTLS are supported with automatically generated certificates.

## Test servers

Use test servers to mock external services without needing to stub network calls or connect to an external network. They are scoped to the current ExUnit test and stop automatically when the test finishes.

## Handlers

Request handlers are matched in the order they were added and consumed after a single match. Any unexpected request or unconsumed handler causes the test to fail.

TestServer intentionally does not provide open-ended expectations because they can hide retries, duplicate requests, and race conditions. When exact network requests are not relevant, consider stubbing the response at the client boundary.

<!-- MDOC !-->

## Installation

Add `test_server` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:test_server, "~> 0.1.22", only: [:test]}
  ]
end
```

## LICENSE

(The MIT License)

Copyright (c) 2022 Dan Schultzer & the Contributors

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the 'Software'), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED 'AS IS', WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
