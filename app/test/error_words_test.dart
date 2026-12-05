import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/host/host_link.dart';
import 'package:herdr_mobile/data/host/host_ports.dart';
import 'package:herdr_mobile/data/services/herdr_transport.dart';
import 'package:herdr_mobile/data/words/error_words.dart';

void main() {
  group('describeError', () {
    test('a herdr error shows its message without the code', () {
      final words = describeError(const HerdrApiException('invalid_request', 'Folder is read-only.'));
      expect(words, 'Folder is read-only.');
    });

    test('a known code gets a sentence of its own, an empty message a fixed one', () {
      expect(describeError(const HerdrApiException('pane_not_found', 'pane p9 not found')), isNot(contains('p9')));
      expect(describeError(const HerdrApiException('error', '')), isNotEmpty);
    });

    test('a dropped connection names the machine and says what to do', () {
      final words = describeError(const HerdrTransportException('socket closed'), machine: 'studio');
      expect(words, contains('studio'));
      expect(words, contains('Retry'));
      expect(words, isNot(contains('socket')));
    });

    test('a fatal failure keeps its message, which says what to change', () {
      expect(
        describeError(const HerdrTransportException('The host key changed.', fatal: true)),
        'The host key changed.',
      );
    });

    test('a failure that is already a sentence is shown as it is, and can still be retried', () {
      const words = 'Rex isn’t running (no socket at /x)';
      expect(describeError(const HerdrTransportException(words, plain: true), machine: 'box'), words);
      expect(describeError(const HerdrTransportException(words), machine: 'box'), contains('box'));
    });

    test('a host helper error keeps the helper’s words, which say what to do', () {
      // The pinned-socket refusal and "not installed" are the only feedback a
      // failed Start gets; a Retry that can never work must not be suggested.
      expect(
        describeError(const HostException('bad_request', 'rex is not installed on this machine')),
        'rex is not installed on this machine',
      );
      expect(describeError(const HostUnsupported('the agent helper is missing on box')), contains('agent helper'));
    });

    test('a host link failure with no words falls to the fixed sentence', () {
      expect(describeError(const HostException('link_lost', ' ')), contains('unexpected'));
    });

    test('a timeout names the machine', () {
      expect(describeError(TimeoutException('x'), machine: 'studio'), contains('studio'));
    });

    test('anything else is a fixed sentence, never the type or the text', () {
      final words = describeError(const FormatException('bad bytes at 4'));
      expect(words, isNot(contains('FormatException')));
      expect(words, isNot(contains('bad bytes')));
    });

    test('without a machine name it still reads', () {
      expect(describeError(const HerdrTransportException('x')), contains('the machine'));
    });
  });
}
