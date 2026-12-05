# Changelog

## v1.0.1 (TBA)

### Fixed

- Fixed HTTPS requests with `TestServer.HTTP.Server.Httpd` on OTP 24 and 25
- Fixed an exception when `TestServer.SSH` fingerprints Ed25519 or Ed448 host keys on OTP 24
- Fixed `TestServer.SSH` startup on OTP 24 setting default test credentials instead of unsupported `:no_auth_needed` option

## v1.0.0 (2026-12-03)

*This release contains breaking changes.*

Requires Elixir 1.15 or higher.

### Breaking changes

- Moved all public functions from `TestServer` to `TestServer.HTTP`
- Moved HTTP server adapters from `TestServer.HTTPServer.*` to `TestServer.HTTP.Server.*`
- Renamed `add/1` to `TestServer.HTTP.handle/1`; it now accepts the `:method` option instead of `:via` and no longer accepts binary method value such as `"POST"`
- Renamed `websocket_init/1` to `TestServer.HTTP.websocket/1`; it now returns the WebSocket directly instead of `{:ok, websocket}`
- Renamed `websocket_info/2` to `TestServer.HTTP.websocket_send/2`; it now accepts options as its second argument instead of a function
- Replaced `x509_suite/0` with `TestServer.HTTP.cacerts/0`, which returns the CA certificates directly
- Changed `TestServer.HTTP.start/1` to return `{:error, reason}` for startup failures, invalid options still raise
- Removed `suppress_warning: true` option in favor of `log: false` option
- `TestServer.HTTP` now defaults binding to `:loopback` IP instead of `ip: :any`

### Added

- Added SSH support with `TestServer.SSH`
- Added TCP support with `TestServer.TCP`
- Added UDP support with `TestServer.UDP`
- Added buffered support for `Plug.Conn.send_chunked/2` to `TestServer.HTTP.Server.Httpd`
- Added support for `Plug.Conn.send_file/3` to `TestServer.HTTP.Server.Httpd`
- Added support for plug tuples in `TestServer.HTTP.plug/2` and `TestServer.HTTP.handle/2`

### Changed

- Made path argument optional for `TestServer.HTTP.handle/3` and `TestServer.HTTP.websocket/3`
- Instance crashes now propagate to the test process instead of being silently ignored

### Fixed

- Fixed bug where `:match` functions that raised errors always matched in `TestServer.HTTP.handle/3` and `TestServer.HTTP.websocket_handle/2`
- Fixed UTF-8 response body handling for `TestServer.HTTP.Server.Httpd`
- Fixed UTF-8 header and request body handling for `TestServer.HTTP.Server.Httpd`
- Fixed invalid host header port parsing in `TestServer.HTTP.Server.Httpd`
- Fixed bracketed IPv6 host header parsing in `TestServer.HTTP.Server.Httpd`
- Fixed query string parsing with extra `?` segments in `TestServer.HTTP.Server.Httpd`
- Fixed `:length` option support for request body reads in `TestServer.HTTP.Server.Httpd`
- Fixed `Bandit` server adapter timeout when discarding an updated conn
- Fixed bug where the servers of `TestServer.HTTP.Server.Httpd`, `TestServer.HTTP.Server.Plug.Cowboy`, and `TestServer.SSH.Server` could outlive crashed test server instances
