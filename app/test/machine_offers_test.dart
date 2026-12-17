import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/host/host_machines.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/repositories/machine_offers.dart';
import 'package:herdr_mobile/data/repositories/machine_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_stores.dart';

const _ubuntu = MachineProfile(id: 'u', label: 'ubuntu', host: 'iki', port: 2224, username: 'pawan');

// The desktop's real list, as the helper answered it on WSL.
const _list = [
  HostMachine(name: 'rei', target: 'rei', host: '127.0.0.1', port: 2222, user: 'pawan'),
  HostMachine(name: 'ubuntu', target: 'ubuntu', host: '127.0.0.1', port: 2224, user: 'pawan'),
  HostMachine(name: 'm1', target: 'pavan@m1', host: 'm1', port: 22, user: 'pavan'),
  HostMachine(name: 'far', target: 'far', unsupported: 'reached through another machine'),
];

Future<(MachineOffers, MachineRepository, MemorySecretStore)> _setUp({List<MachineProfile> more = const []}) async {
  SharedPreferences.setMockInitialValues({});
  final secrets = MemorySecretStore()..secrets['u'] = const MachineSecrets(privateKeyPem: 'PEM', passphrase: 'pw');
  final repo = MachineRepository(profiles: MemoryProfileStore()..profiles = [_ubuntu, ...more], secrets: secrets);
  await repo.load();
  final offers = MachineOffers(repo)..heard('u', _list);
  return (offers, repo, secrets);
}

void main() {
  test('offers the machines the phone lacks, a loopback one at the source\'s address', () async {
    final (offers, _, _) = await _setUp();
    final offer = offers.offers.single;
    // ubuntu itself (127.0.0.1:2224 is iki:2224) is not offered.
    expect(offer.machines.map((m) => m.address), ['pawan@iki:2222', 'pavan@m1']);
    expect(offer.unavailable.single.reason, 'reached through another machine');
  });

  test('a machine already on the phone is not offered, whatever its name', () async {
    final (offers, _, _) = await _setUp(
      more: [const MachineProfile(id: 'r', label: 'work', host: 'IKI', port: 2222, username: 'pawan')],
    );
    expect(offers.offers.single.machines.map((m) => m.name), ['m1']);
  });

  test('adding copies the source key, as herdr-core, and unticks what was left', () async {
    final (offers, repo, secrets) = await _setUp();
    final offer = offers.offers.single;
    final added = await offers.add(offer, {offer.machines.first.key});
    expect(added, 1);
    final rei = repo.machines.firstWhere((m) => m.label == 'rei');
    expect((rei.host, rei.port, rei.username, rei.backend), ('iki', 2222, 'pawan', Multiplexer.core));
    expect(secrets.secrets[rei.id]?.privateKeyPem, 'PEM');
    expect(secrets.secrets[rei.id]?.passphrase, 'pw');
    // m1 was left unticked: no longer ticked, here or after a restart, but still there to add.
    expect(offers.offers.single.machines, isEmpty);
    final again = MachineOffers(repo);
    await pumpEventQueue();
    again.heard('u', _list);
    final skipped = again.offers.single;
    expect(skipped.machines, isEmpty);
    expect(skipped.declined.map((m) => m.name), ['m1']);
    expect(await again.add(skipped, {skipped.declined.single.key}), 1);
    expect(again.offers, isEmpty);
  });

  test('a machine named like one the phone has is offered unticked: likely the same computer elsewhere', () async {
    final (offers, _, _) = await _setUp(
      more: [const MachineProfile(id: 'r', label: 'rei', host: 'rei.tail.ts.net', port: 22, username: 'pawan')],
    );
    final offer = offers.offers.single;
    expect(offer.machines.map((m) => m.name), ['m1']);
    expect(offer.declined.map((m) => m.name), ['rei']);
  });

  test('a home network address is offered unticked: away from home it cannot connect', () async {
    final (offers, _, _) = await _setUp();
    offers.heard('u', const [
      HostMachine(name: 'niri', target: 'niri', host: '192.168.1.100', port: 22, user: 'pawan'),
      HostMachine(name: 'nas', target: 'nas', host: '10.0.0.5', port: 22, user: 'pawan'),
      HostMachine(name: 'ts', target: 'ts', host: '100.93.190.16', port: 22, user: 'pawan'),
    ]);
    final offer = offers.offers.single;
    expect(offer.machines.map((m) => m.name), ['ts']);
    expect(offer.declined.map((m) => m.name), ['niri', 'nas']);
  });

  test('a bracketed IPv6 loopback is the source; a name that starts with 127. is not', () async {
    final (offers, _, _) = await _setUp();
    offers.heard('u', const [
      HostMachine(name: 'v6', target: 'v6', host: '[::1]', port: 2230, user: 'pawan'),
      HostMachine(name: 'odd', target: 'odd', host: '127.example.com', port: 22, user: 'pawan'),
    ]);
    expect(offers.offers.single.machines.map((m) => m.address), ['pawan@iki:2230', 'pawan@127.example.com']);
  });

  test('a source that signs in with a password offers nothing (there is no key to borrow)', () async {
    SharedPreferences.setMockInitialValues({});
    final repo = MachineRepository(
      profiles: MemoryProfileStore()..profiles = [_ubuntu.copyWith(auth: SshAuth.password)],
      secrets: MemorySecretStore(),
    );
    await repo.load();
    expect((MachineOffers(repo)..heard('u', _list)).offers, isEmpty);
  });
}
