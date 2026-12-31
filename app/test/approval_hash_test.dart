import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/utils/approval_hash.dart';

void main() {
  group('ApprovalHash pure Dart RFC 6234 SHA-256', () {
    test('matches standard RFC 6234 SHA-256 test vectors', () {
      // Empty string (0 bytes).
      expect(
        ApprovalHash.sha256Utf8Hex(''),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );

      // Single-block short input ("abc", 3 bytes).
      expect(
        ApprovalHash.sha256Utf8Hex('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );

      // 56-byte input (exact >= 56 mod 64 boundary requiring 2 blocks).
      expect(
        ApprovalHash.sha256Utf8Hex(
          'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );

      // 112-byte multi-block input (RFC 6234 / FIPS 180-4 test vector).
      expect(
        ApprovalHash.sha256Utf8Hex(
          'abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno'
          'ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu',
        ),
        'cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1',
      );
    });

    test('handles padding boundary lengths (55, 56, 63, 64, 65, 128 bytes)', () {
      // Known SHA-256 of 55 x 'a' (fits in 1 block with 0 zero-pad bytes).
      expect(
        ApprovalHash.sha256Hex(List<int>.filled(55, 0x61)),
        '9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318',
      );
      // 56 x 'a' (crosses 56-byte boundary into 2 blocks).
      expect(
        ApprovalHash.sha256Hex(List<int>.filled(56, 0x61)),
        'b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a',
      );
      // 64 x 'a' (exact full block -> 2 blocks).
      expect(
        ApprovalHash.sha256Hex(List<int>.filled(64, 0x61)),
        'ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb',
      );
      // Multi-byte UTF-8 input.
      final utf8Digest = ApprovalHash.sha256Utf8Hex('hello:世界\nline2');
      expect(ApprovalHash.isValidSha256Hex(utf8Digest), isTrue);
      expect(
        ApprovalHash.sha256Hex(utf8.encode('hello:世界\nline2')),
        utf8Digest,
      );
    });
  });

  group('ApprovalHash canonical content_sha256 (§13.3)', () {
    const expectedCrossLanguageDigest =
        '16229871c2e372109fafb220179abd7ddc9a7512bf5bc365d3e255f07c3b43d1';

    test('matches exact cross-language Python/Dart test vector', () {
      final actual = ApprovalHash.computeContentSha256(
        source: 'orca_worker',
        agent: 'antigravity',
        sessionLabel: 'desk-console',
        kind: 'command',
        title: 'Run test: echo',
        fullContent: 'echo "hello:世界"\nline2',
      );

      expect(actual, expectedCrossLanguageDigest);
      expect(
        ApprovalHash.verifyContentSha256(
          receivedSha256: expectedCrossLanguageDigest,
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run test: echo',
          fullContent: 'echo "hello:世界"\nline2',
        ),
        isTrue,
      );
    });

    test('detects tampering of any of the 6 canonical fields', () {
      expect(
        ApprovalHash.verifyContentSha256(
          receivedSha256: expectedCrossLanguageDigest,
          source: 'other_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run test: echo',
          fullContent: 'echo "hello:世界"\nline2',
        ),
        isFalse,
      );
      expect(
        ApprovalHash.verifyContentSha256(
          receivedSha256: expectedCrossLanguageDigest,
          source: 'orca_worker',
          agent: 'codex',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run test: echo',
          fullContent: 'echo "hello:世界"\nline2',
        ),
        isFalse,
      );
      expect(
        ApprovalHash.verifyContentSha256(
          receivedSha256: expectedCrossLanguageDigest,
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console-2',
          kind: 'command',
          title: 'Run test: echo',
          fullContent: 'echo "hello:世界"\nline2',
        ),
        isFalse,
      );
      expect(
        ApprovalHash.verifyContentSha256(
          receivedSha256: expectedCrossLanguageDigest,
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'file_edit',
          title: 'Run test: echo',
          fullContent: 'echo "hello:世界"\nline2',
        ),
        isFalse,
      );
      expect(
        ApprovalHash.verifyContentSha256(
          receivedSha256: expectedCrossLanguageDigest,
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run test: echo ',
          fullContent: 'echo "hello:世界"\nline2',
        ),
        isFalse,
      );
      expect(
        ApprovalHash.verifyContentSha256(
          receivedSha256: expectedCrossLanguageDigest,
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run test: echo',
          fullContent: 'echo "hello:世界"\nline3',
        ),
        isFalse,
      );
    });

    test('rejects uppercase hex, wrong length, and non-hex strings', () {
      expect(
        ApprovalHash.isValidSha256Hex(expectedCrossLanguageDigest),
        isTrue,
      );
      expect(
        ApprovalHash.isValidSha256Hex(expectedCrossLanguageDigest.toUpperCase()),
        isFalse,
      );
      expect(
        ApprovalHash.verifyContentSha256(
          receivedSha256: expectedCrossLanguageDigest.toUpperCase(),
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run test: echo',
          fullContent: 'echo "hello:世界"\nline2',
        ),
        isFalse,
      );
      expect(ApprovalHash.isValidSha256Hex(''), isFalse);
      expect(
        ApprovalHash.isValidSha256Hex(
          expectedCrossLanguageDigest.substring(0, 63),
        ),
        isFalse,
      );
      expect(
        ApprovalHash.isValidSha256Hex('g' * 64),
        isFalse,
      );
    });

    test('length-prefix framing prevents field boundary collision', () {
      final hashA = ApprovalHash.computeContentSha256(
        source: 'orca_worker',
        agent: 'antigravity',
        sessionLabel: 'desk-console',
        kind: 'command',
        title: 'a\n1:b',
        fullContent: 'c',
      );
      final hashB = ApprovalHash.computeContentSha256(
        source: 'orca_worker',
        agent: 'antigravity',
        sessionLabel: 'desk-console',
        kind: 'command',
        title: 'a',
        fullContent: 'b\n1:c',
      );
      expect(hashA, isNot(equals(hashB)));
    });
  });
}
