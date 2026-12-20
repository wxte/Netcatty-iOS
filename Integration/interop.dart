import 'dart:io';
import 'dart:convert';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/sync/netcatty_crypto.dart';

Future<void> main(List<String> args) async {
  const password = 'netcatty 本地测试用例';
  if (args.first == 'make') {
    final vault = VaultData.fromJson({
      'hosts': [
        {'id':'demo','label':'测试主机','hostname':'fixture.invalid','username':'demo','sshTcpConnectTimeoutSeconds':12,
        'keepaliveOverride':true,'keepaliveInterval':0,'sshAuthReadyTimeoutSeconds':45,'proxyProfileId':'fixture-1',
        'environmentVariables':[{'name':'LANG','value':'zh_CN.UTF-8'}],'identityFileId':'id-1','tags':['tag'],'pinned':true, 'group':'A'},
        {'id':'telnet','label':'终端','hostname':'console.invalid','protocol':'telnet','port':2323,'username':''}
      ],
      'keys':[{'id':'id-1','label':'test','privateKey':'dummy','passphrase':'test-only'}],
      'proxyProfiles':[{'id':'fixture-1','config':{'type':'socks5','port':1080,'host':'relay.invalid'}}],
      'customGroups':['A'],
      'snippets':[{'id':'sample','label':'显示目录','command':'pwd','noAutoRun':true}]
    });
    final x = await NetcattyCrypto.encrypt(vault:vault, password:password, deviceId:'test',deviceName:'fixture',appVersion:'1.14');
    await File("build/fromMobile.json").writeAsString(jsonEncode(x.toJson()));
    print('Mobile encrypted test fixture created');
  } else {
    final file = SyncedVaultFile.fromJson(jsonDecode(await File('build/fromNative.json').readAsString()));
    final vault = await NetcattyCrypto.decrypt(file,password);
    final ssh=vault.hosts.first;
    if (vault.hosts.length!=2 || ssh.data['sshAuthReadyTimeoutSeconds']!=45 || ssh.data['sshTcpConnectTimeoutSeconds']!=12
      || ssh.data['keepaliveInterval']!=0 || !ssh.pinned || ssh.group!='A' || ssh.identityFileId!=vault.keys.single.id
      || ssh.proxyConfig?.host!='relay.invalid' || ssh.tags.single!='tag' || vault.snippets.single.command!='pwd'
      || vault.hosts.last.protocol.name!='telnet' || vault.hosts.last.port!=2323 || vault.keys.single.passphrase!='test-only') {
        throw StateError('Roundtrip failed');
    }
    print('Flutter -> Swift -> Flutter encrypted archive passed');
  }
}
