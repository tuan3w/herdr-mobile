import '../models/work_record.dart';
import '../services/herdr_transport.dart';
import 'host_link.dart';
import 'host_ports.dart' show HostUnsupported;

/// The machine's work records, asked of the agent helper (`work.feed`,
/// `rust/crates/host/src/svc/work.rs`). Throws [HostUnsupported] when the
/// machine cannot answer: no helper, a helper from before `work`, or no `work`
/// with `feed` on the machine; [HostException] or [HostLinkLost] otherwise.
class HostWork {
  HostWork(this._transport);

  final HerdrTransport _transport;

  Future<Object?> _call(String method, [Map<String, Object?> args = const {}, Duration? timeout]) async {
    try {
      return await _transport.hostCall('work', method, args, timeout);
    } on HostException catch (e) {
      if (const {'unavailable', 'unknown_service', 'unknown_method'}.contains(e.code)) {
        throw HostUnsupported(e.message);
      }
      rethrow;
    }
  }

  /// Marks the record [slug] done (`work set <slug> status=done` on the
  /// machine). A [HostException] whose message is the reason when the machine
  /// refuses (a failing `openspec validate`, say); [HostUnsupported] as [feed].
  Future<void> done(String slug) async {
    await _call('done', {'slug': slug}, const Duration(seconds: 25));
  }

  Future<List<WorkRecord>> feed() async {
    final answer = await _call('feed');
    if (answer is! Map || answer['records'] is! List) {
      throw const HostException('bad_response', 'work.feed answered something else');
    }
    return [for (final r in answer['records'] as List) ?WorkRecord.tryParse(r)];
  }
}
