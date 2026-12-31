import 'dart:convert';
import 'dart:typed_data';

/// Pure Dart RFC 6234 SHA-256 implementation and Protocol v0.8 canonical
/// `content_sha256` verification utilities (`shared/protocol.md` §13.3).
///
/// Zero external pub dependencies.
abstract final class ApprovalHash {
  static final RegExp _sha256HexPattern = RegExp(r'^[a-f0-9]{64}$');

  static const List<int> _initialHash = <int>[
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ];

  static const List<int> _roundConstants = <int>[
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  /// Computes the 32-byte RFC 6234 SHA-256 digest of [data].
  static Uint8List sha256Bytes(List<int> data) {
    final byteLen = data.length;
    final rem = (byteLen + 1) % 64;
    final zeroPad = rem <= 56 ? (56 - rem) : (64 - rem + 56);
    final totalLen = byteLen + 1 + zeroPad + 8;

    final padded = Uint8List(totalLen);
    for (var i = 0; i < byteLen; i++) {
      padded[i] = data[i] & 0xFF;
    }
    padded[byteLen] = 0x80;

    // 64-bit big-endian bit length (works cleanly on both VM and JS targets).
    final bitLenHigh = (byteLen >>> 29) & 0xFFFFFFFF;
    final bitLenLow = (byteLen << 3) & 0xFFFFFFFF;
    final lenOffset = totalLen - 8;
    padded[lenOffset] = (bitLenHigh >>> 24) & 0xFF;
    padded[lenOffset + 1] = (bitLenHigh >>> 16) & 0xFF;
    padded[lenOffset + 2] = (bitLenHigh >>> 8) & 0xFF;
    padded[lenOffset + 3] = bitLenHigh & 0xFF;
    padded[lenOffset + 4] = (bitLenLow >>> 24) & 0xFF;
    padded[lenOffset + 5] = (bitLenLow >>> 16) & 0xFF;
    padded[lenOffset + 6] = (bitLenLow >>> 8) & 0xFF;
    padded[lenOffset + 7] = bitLenLow & 0xFF;

    var h0 = _initialHash[0];
    var h1 = _initialHash[1];
    var h2 = _initialHash[2];
    var h3 = _initialHash[3];
    var h4 = _initialHash[4];
    var h5 = _initialHash[5];
    var h6 = _initialHash[6];
    var h7 = _initialHash[7];

    final w = Uint32List(64);

    for (var offset = 0; offset < totalLen; offset += 64) {
      for (var i = 0; i < 16; i++) {
        final j = offset + i * 4;
        w[i] = ((padded[j] << 24) |
                (padded[j + 1] << 16) |
                (padded[j + 2] << 8) |
                padded[j + 3]) &
            0xFFFFFFFF;
      }

      for (var i = 16; i < 64; i++) {
        final w15 = w[i - 15];
        final w2 = w[i - 2];
        final s0 = _rotr32(w15, 7) ^ _rotr32(w15, 18) ^ (w15 >>> 3);
        final s1 = _rotr32(w2, 17) ^ _rotr32(w2, 19) ^ (w2 >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
      }

      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      var f = h5;
      var g = h6;
      var h = h7;

      for (var i = 0; i < 64; i++) {
        final s1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
        final ch = (e & f) ^ ((~e & 0xFFFFFFFF) & g);
        final temp1 = (h + s1 + ch + _roundConstants[i] + w[i]) & 0xFFFFFFFF;
        final s0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xFFFFFFFF;

        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xFFFFFFFF;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xFFFFFFFF;
      }

      h0 = (h0 + a) & 0xFFFFFFFF;
      h1 = (h1 + b) & 0xFFFFFFFF;
      h2 = (h2 + c) & 0xFFFFFFFF;
      h3 = (h3 + d) & 0xFFFFFFFF;
      h4 = (h4 + e) & 0xFFFFFFFF;
      h5 = (h5 + f) & 0xFFFFFFFF;
      h6 = (h6 + g) & 0xFFFFFFFF;
      h7 = (h7 + h) & 0xFFFFFFFF;
    }

    final digest = Uint8List(32);
    final words = <int>[h0, h1, h2, h3, h4, h5, h6, h7];
    for (var i = 0; i < 8; i++) {
      final word = words[i];
      final j = i * 4;
      digest[j] = (word >>> 24) & 0xFF;
      digest[j + 1] = (word >>> 16) & 0xFF;
      digest[j + 2] = (word >>> 8) & 0xFF;
      digest[j + 3] = word & 0xFF;
    }
    return digest;
  }

  /// Computes the 64-character lowercase hex RFC 6234 SHA-256 digest of [data].
  static String sha256Hex(List<int> data) {
    final digest = sha256Bytes(data);
    final buffer = StringBuffer();
    for (final byte in digest) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// Computes the 64-character lowercase hex SHA-256 digest of UTF-8 [text].
  static String sha256Utf8Hex(String text) => sha256Hex(utf8.encode(text));

  /// Returns `true` if [value] is a valid 64-character lowercase hex SHA-256 string.
  static bool isValidSha256Hex(String value) =>
      _sha256HexPattern.hasMatch(value);

  /// Computes the Protocol v0.8 canonical `content_sha256` digest per
  /// `shared/protocol.md` §13.3:
  ///
  /// Fixed 6 fields in exact order:
  /// `[source, agent, sessionLabel, kind, title, fullContent]`.
  /// Each field is UTF-8 encoded to `raw` and appended as:
  /// `ascii("${raw.length}:") + raw + [0x0A]`.
  static String computeContentSha256({
    required String source,
    required String agent,
    required String sessionLabel,
    required String kind,
    required String title,
    required String fullContent,
  }) {
    final fields = <String>[
      source,
      agent,
      sessionLabel,
      kind,
      title,
      fullContent,
    ];
    final builder = BytesBuilder(copy: false);
    for (final value in fields) {
      final raw = utf8.encode(value);
      builder.add(ascii.encode('${raw.length}:'));
      builder.add(raw);
      builder.addByte(0x0A);
    }
    return sha256Hex(builder.takeBytes());
  }

  /// Independently recomputes canonical `content_sha256` and verifies that
  /// [receivedSha256] is a valid 64-char lowercase hex string matching the
  /// recomputed digest.
  static bool verifyContentSha256({
    required String receivedSha256,
    required String source,
    required String agent,
    required String sessionLabel,
    required String kind,
    required String title,
    required String fullContent,
  }) {
    if (!isValidSha256Hex(receivedSha256)) {
      return false;
    }
    final expected = computeContentSha256(
      source: source,
      agent: agent,
      sessionLabel: sessionLabel,
      kind: kind,
      title: title,
      fullContent: fullContent,
    );
    return _constantTimeEquals(receivedSha256, expected);
  }

  static int _rotr32(int value, int shift) {
    return ((value >>> shift) | (value << (32 - shift))) & 0xFFFFFFFF;
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
