# Citadel 0.12.1

The SFTP encoder writes the packet and UTF-8 field lengths using capacity-growing writes so that empty or nearly full output buffers are handled safely.

The input validation limit for encrypted OpenSSH keys accepts up to 256 bcrypt rounds, including 128-round keys. The importer uses the full cost specified by each key.

The app disables the default SFTP operation logger to keep remote paths out of the console. PTY cleanup accepts a channel already closed by the peer and preserves the original error.

[Orlandos Citadel](https://github.com/orlandos-nl/Citadel/tree/ae8562f895de06ccb86fdb1cbb65fd99c8976e12) library targets, distributed under the original [MIT license](LICENSE). Examples, tests and example-only dependencies have been omitted.

Netcatty uses the negotiated SFTP v3 packet format for SSH_FXP_RENAME. The serializer omits the extra flags field when flags are zero. The parser also accepts the v3 format without flags. This avoids SSH_FX_BAD_MESSAGE during upload finalization and rename on strict v3 servers such as AsyncSSH. See [SFTP v3 §6.5](https://datatracker.ietf.org/doc/html/draft-ietf-secsh-filexfer-02#section-6.5). Retest a multichunk upload and a Unicode rename when updating the dependency.

The client also applies the configured TCP keepalive interval on Darwin, sets a login deadline, closes the channel on handshake failure, and optionally installs a transport initializer before starting SSH. Netcatty uses the initializer for user-configured HTTP CONNECT and SOCKS5 connections. Server host key verification remains mandatory.

Netcatty adds a bounded SSH exec request for Catty. Cancellation and timeouts close only the request's channel. The handler collects stdout and stderr under one byte limit and requires an exit status. The loopback tests in Integration verify the PTY remains usable after cancellation.
