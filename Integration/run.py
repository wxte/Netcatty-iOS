import zipfile
import asyncssh, asyncio, os, secrets, tempfile

password = secrets.token_hex(24)
client_identity = asyncssh.generate_private_key('ssh-ed25519')
curves = [asyncssh.generate_private_key('ecdsa-sha2-nistp' + bits) for bits in ('256','384','521')]
class Server(asyncssh.SSHServer):
    def connection_requested(self, dest_host, dest_port, orig_host, orig_port):
        return dest_host == '127.0.0.1' and dest_port == port
    def begin_auth(self, username):
        return True
    def password_auth_supported(self):
        return True
    def public_key_auth_supported(self):
        return True
    def validate_public_key(self, username, key):
        return username == 'tester' and any(k.convert_to_public() == key for k in [client_identity]+curves)
    def validate_password(self, username, p):
        return username == 'tester' and p == password

exec_channels = {'opened': 0, 'closed': 0}

async def echo(proc):
    if proc.command is not None:
        # Match only the app's built-in queries. The fixture never executes commands.
        if proc.command.startswith('docker image ls --format '):
            exec_channels['opened'] += 1
            # Only the client can finish this command. Observe the actual SSH CLOSE.
            await proc.wait_closed()
            exec_channels['closed'] += 1
            return
        elif proc.command == 'docker compose ls':
            proc.stdout.write('opened={opened} closed={closed}\n'.format(**exec_channels))
            proc.exit(0)
            return
        elif proc.command == 'uptime':
            proc.stdout.write('fixture-output\n')
            proc.stderr.write('fixture-error\n')
            proc.exit(7)
            return
        elif proc.command == 'date -u':
            proc.stdout.write('incomplete\n')
            proc.close()  # Missing exit-status must not become a successful result.
            return
        elif proc.command == 'nproc':
            # Cross the total response cap without exceeding the transport's packet limit.
            for _ in range(24):
                proc.stdout.write('x' * 16_000)
                await proc.stdout.drain()
            proc.stderr.write('!')
            proc.exit(0)
            return
        elif proc.command == 'df -hP':
            name = 'read'
        elif "printf 'uptime='" in proc.command:
            name = 'overview'
        elif 'ps -eo pid=' in proc.command or proc.command == 'ps -eo pid,pcpu,pmem,comm --sort=-pcpu | head -n 10':
            name = 'processes'
        elif 'systemctl --no-pager' in proc.command:
            name = 'services'
        else:
            raise AssertionError('unexpected fixture request')
        proc.stdout.write(f'fixture-{name} token=dummy-secret\n')
        await proc.stdout.drain()
        proc.exit(0)
        return
    assert proc.get_terminal_type() == "xterm-256color"
    while True:
        try:
            line = await proc.stdin.readline()
            break
        except asyncssh.TerminalSizeChanged:
            continue
    assert proc.env.get("LANG") == "en_US.UTF-8"
    proc.stdout.write("RECEIVED-" + line)
    await proc.stdout.drain()
    proc.exit(0)

async def telnet(reader, writer):
    try:
        writer.write(b'\xff\xfb')
        await writer.drain()
        await asyncio.sleep(0.02)
        writer.write(b'\x01\xff\xfd\x1f\xff\xfd\x18\xff\xfa\x18\x01\xff\xf0hello\r\n')
        await writer.drain()
        request = await asyncio.wait_for(reader.readuntil(b'Hi-Netcatty\r\n'), 6)
        assert b'\xff\xfd\x01' in request and b'xterm-256color' in request
        assert b'\xff\xfa\x1f\x00\x5a\x00\x20\xff\xf0' in request
        writer.write(b'passed-telnet\r\n')
        await writer.drain()
    finally:
        writer.close()

async def local_fixture(reader, writer):
    first = await reader.readexactly(1)
    if first == b'C':
        head = first + await reader.readuntil(b'\r\n\r\n')
        assert head.startswith(f'CONNECT 127.0.0.1:{port} HTTP/1.1\r\n'.encode())
        reply = b'HTTP/1.1 200 OK\r\n\r\n'
    else:
        assert first + await reader.readexactly(2) == b'\x05\x01\x02'
        writer.write(b'\x05\x02')
        assert await reader.readexactly(7) == b'\x01\x02ab\x02cd'
        writer.write(b'\x01\x00')
        assert await reader.readexactly(10) == b'\x05\x01\x00\x01\x7f\x00\x00\x01'+port.to_bytes(2,'big')
        reply = b'\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x01'
    other, dest = await asyncio.open_connection('127.0.0.1',port)
    writer.write(reply[:-1])
    await writer.drain()
    await asyncio.sleep(0.03)
    writer.write(reply[-1:] + await other.readuntil(b'\n'))
    async def pipe(a,b):
        try:
            while data := await a.read(16384):
                b.write(data)
                await b.drain()
        finally:
            b.close()
    await asyncio.gather(pipe(other,writer),pipe(reader,dest),return_exceptions=True)

async def run():
    global port
    fixture = await asyncio.start_server(local_fixture,'127.0.0.1',0)
    tcp = await asyncio.start_server(telnet,'127.0.0.1',0)
    with tempfile.TemporaryDirectory() as home, tempfile.TemporaryDirectory() as local:
        async with await asyncssh.create_server(Server, '127.0.0.1', 0,
                server_host_keys=[asyncssh.generate_private_key('ssh-ed25519')],
                process_factory=echo, sftp_factory=lambda chan: asyncssh.SFTPServer(chan, chroot=home)) as server:
            port = server.get_port()
            p = await asyncio.create_subprocess_exec('build/Smoke/.build/debug/Smoke',str(port),local,str(tcp.sockets[0].getsockname()[1]),
                env=dict(os.environ,TEST_LOGIN=password,TEST_FIXTURE=str(fixture.sockets[0].getsockname()[1]),
                    TEST_CURVES='|'.join(k.export_private_key('pkcs8-pem').decode() for k in curves),
                    TEST_EPHEMERAL=client_identity.export_private_key('openssh', passphrase=password, cipher_name="aes256-ctr").decode()))
            try:
                rc = await asyncio.wait_for(p.wait(), 55)
            finally:
                if p.returncode is None:
                    p.kill()
            if rc == 0:
                with zipfile.ZipFile(os.path.join(local,'fixture.zip')) as archive:
                    assert archive.testzip() is None
                    assert archive.read('目录/文本.txt') == '测试'.encode()
                    assert archive.read('目录/empty') == b''
                    assert archive.read('block.bin') == bytes(x % 251 for x in range(230000))
                    print('Independent ZIP reader passed')
            raise SystemExit(rc)

asyncio.run(run())
