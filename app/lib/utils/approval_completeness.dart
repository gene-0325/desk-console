import 'package:flutter/foundation.dart';

/// Structured result of client-side fail-closed completeness verification
/// (Plan B2, Protocol v0.9).
@immutable
class ApprovalCompletenessResult {
  const ApprovalCompletenessResult({
    required this.isComplete,
    this.reason,
  });

  final bool isComplete;
  final String? reason;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ApprovalCompletenessResult &&
        other.isComplete == isComplete &&
        other.reason == reason;
  }

  @override
  int get hashCode => Object.hash(isComplete, reason);

  @override
  String toString() =>
      'ApprovalCompletenessResult(isComplete: $isComplete, reason: $reason)';
}

/// Pure Dart client-side fail-closed `content_complete` verifier (Plan B2).
///
/// The mobile client NEVER trusts `approval_request.content_complete` alone;
/// it independently verifies whitespace, ellipsis truncation, length caps,
/// and unified diff hunk line counts before granting Allow eligibility.
///
/// Zero external pub dependencies.
abstract final class ApprovalCompleteness {
  /// Upstream truncation cap (characters). Any length `>= 2000` is treated as
  /// potentially truncated (fail-closed).
  static const int maxCompleteLength = 2000;

  /// Only `command` and `file_edit` requests are eligible for remote Allow.
  static const Set<String> allowEligibleKinds = <String>{
    'command',
    'file_edit',
  };

  /// Matches unified diff hunk headers: `@@ -oldStart[,oldCount] +newStart[,newCount] @@`.
  static final RegExp unifiedDiffHunkPattern =
      RegExp(r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@');

  static const String _ellipsis = '\u2026';
  static const String _noNewlineMarker = r'\ No newline at end of file';

  /// Returns `true` iff [kind] is eligible for remote Allow (`command` or `file_edit`).
  static bool isAllowEligibleKind(String kind) =>
      allowEligibleKinds.contains(kind.trim().toLowerCase());

  /// Extracts the diff body portion from a `file_edit` [fullContent].
  ///
  /// Handles both pure unified diffs and `"<path or header>\n<diff>"` payloads:
  /// when the first line is not a diff header line and the remaining content
  /// contains a diff marker (`@@ `, `--- `, `diff --git `), strips the first
  /// header line (and its single line break) so path headers do not skew the
  /// 2000-character diff-body cap check. Otherwise returns [fullContent] as-is.
  static String extractFileEditDetailPortion(String fullContent) {
    final normalized = fullContent.replaceAll('\r\n', '\n');
    final firstNewline = normalized.indexOf('\n');
    if (firstNewline < 0) {
      return fullContent;
    }

    final firstLine = normalized.substring(0, firstNewline);
    if (_isDiffStartLine(firstLine)) {
      return fullContent;
    }

    final remainderNormalized = normalized.substring(firstNewline + 1);
    final remainderTrimmedLeft = remainderNormalized.trimLeft();
    if (_startsWithDiffHeader(remainderTrimmedLeft) ||
        _containsUnifiedDiffHunk(remainderNormalized)) {
      return remainderNormalized;
    }
    return fullContent;
  }

  /// Independently verifies whether an approval request's content is complete
  /// and untruncated (fail-closed).
  static ApprovalCompletenessResult evaluate({
    required String kind,
    required String title,
    required String fullContent,
  }) {
    if (title.trim().isEmpty || fullContent.trim().isEmpty) {
      return const ApprovalCompletenessResult(
        isComplete: false,
        reason: 'empty_content',
      );
    }

    if (_endsWithEllipsis(title) || _endsWithEllipsis(fullContent)) {
      return const ApprovalCompletenessResult(
        isComplete: false,
        reason: 'ellipsis_truncated',
      );
    }

    final cleanKind = kind.trim().toLowerCase();
    if (cleanKind == 'file_edit') {
      if (title.length >= maxCompleteLength) {
        return const ApprovalCompletenessResult(
          isComplete: false,
          reason: 'title_length_cap_reached',
        );
      }

      final detailPortion = extractFileEditDetailPortion(fullContent);
      if (detailPortion.trim().isEmpty) {
        return const ApprovalCompletenessResult(
          isComplete: false,
          reason: 'missing_file_diff',
        );
      }
      if (_endsWithEllipsis(detailPortion)) {
        return const ApprovalCompletenessResult(
          isComplete: false,
          reason: 'ellipsis_truncated',
        );
      }
      if (detailPortion.length >= maxCompleteLength) {
        return const ApprovalCompletenessResult(
          isComplete: false,
          reason: 'diff_length_cap_reached',
        );
      }

      return _verifyUnifiedDiffHunks(detailPortion);
    }

    if (cleanKind == 'command') {
      if (title.length >= maxCompleteLength ||
          fullContent.length >= maxCompleteLength) {
        return const ApprovalCompletenessResult(
          isComplete: false,
          reason: 'length_cap_reached',
        );
      }
      return const ApprovalCompletenessResult(isComplete: true);
    }

    // Other kinds: fail-closed on length cap; Allow eligibility is separately
    // blocked by [isAllowEligibleKind].
    if (title.length >= maxCompleteLength ||
        fullContent.length >= maxCompleteLength) {
      return const ApprovalCompletenessResult(
        isComplete: false,
        reason: 'length_cap_reached',
      );
    }
    return const ApprovalCompletenessResult(isComplete: true);
  }

  /// Convenience boolean wrapper around [evaluate].
  static bool isLocallyComplete({
    required String kind,
    required String title,
    required String fullContent,
  }) {
    return evaluate(
      kind: kind,
      title: title,
      fullContent: fullContent,
    ).isComplete;
  }

  /// Computes client-side Allow eligibility enforcing dual-end consistency:
  /// `allowedActions.contains('allow') && isAllowEligibleKind(kind) &&
  ///  serverContentComplete && localCompletenessOk && hashValid`.
  static bool canAllow({
    required List<String> allowedActions,
    required String kind,
    required bool serverContentComplete,
    required bool localCompletenessOk,
    required bool hashValid,
  }) {
    return allowedActions.contains('allow') &&
        isAllowEligibleKind(kind) &&
        serverContentComplete &&
        localCompletenessOk &&
        hashValid;
  }

  static ApprovalCompletenessResult _verifyUnifiedDiffHunks(String diffText) {
    final normalized = diffText.replaceAll('\r\n', '\n');
    final lines = normalized.split('\n');
    // Ignore only the single trailing empty element produced by a final '\n'.
    if (lines.isNotEmpty && lines.last.isEmpty && normalized.endsWith('\n')) {
      lines.removeLast();
    }

    final hunks = <_DiffHunkHeader>[];
    for (var i = 0; i < lines.length; i++) {
      final match = unifiedDiffHunkPattern.firstMatch(lines[i]);
      if (match != null) {
        final oldCount =
            match.group(2) != null ? int.parse(match.group(2)!) : 1;
        final newCount =
            match.group(4) != null ? int.parse(match.group(4)!) : 1;
        hunks.add(
          _DiffHunkHeader(
            lineIndex: i,
            oldCount: oldCount,
            newCount: newCount,
          ),
        );
      }
    }

    if (hunks.isEmpty) {
      return const ApprovalCompletenessResult(
        isComplete: false,
        reason: 'missing_diff_hunk',
      );
    }

    for (var h = 0; h < hunks.length; h++) {
      final hunk = hunks[h];
      final endIndex =
          (h + 1) < hunks.length ? hunks[h + 1].lineIndex : lines.length;

      var actualOld = 0;
      var actualNew = 0;
      var breakIndex = endIndex;

      for (var i = hunk.lineIndex + 1; i < endIndex; i++) {
        final line = lines[i];

        if (line.trim() == _ellipsis || _endsWithEllipsis(line)) {
          return const ApprovalCompletenessResult(
            isComplete: false,
            reason: 'hunk_ellipsis_truncated',
          );
        }
        if (line.startsWith('diff --git ') ||
            line.startsWith('index ') ||
            line.startsWith('--- ') ||
            line.startsWith('+++ ')) {
          // Next file header terminates the current hunk.
          breakIndex = i;
          break;
        }
        if (line == _noNewlineMarker) {
          continue;
        }

        if (line.startsWith('-')) {
          actualOld += 1;
        } else if (line.startsWith('+')) {
          actualNew += 1;
        } else if (line.startsWith(' ')) {
          actualOld += 1;
          actualNew += 1;
        } else {
          // Any non-diff line (blank separator, Orca file-path separator before
          // the next hunk, trailing text, or mid-hunk corruption) terminates
          // the current hunk (fail-closed if counts are not yet satisfied).
          breakIndex = i;
          break;
        }
      }

      if (actualOld != hunk.oldCount || actualNew != hunk.newCount) {
        return const ApprovalCompletenessResult(
          isComplete: false,
          reason: 'diff_hunk_mismatch',
        );
      }

      // Inspect remaining lines between the terminated hunk and the next `@@`
      // header (or EOF) to catch mid-stream truncation or orphaned diff lines.
      for (var i = breakIndex; i < endIndex; i++) {
        final trailing = lines[i];
        if (trailing.trim() == _ellipsis || _endsWithEllipsis(trailing)) {
          return const ApprovalCompletenessResult(
            isComplete: false,
            reason: 'hunk_ellipsis_truncated',
          );
        }
        final isFileHeader = trailing.startsWith('--- ') ||
            trailing.startsWith('+++ ') ||
            trailing.startsWith('diff --git ') ||
            trailing.startsWith('index ');
        if (!isFileHeader &&
            (trailing.startsWith('+') || trailing.startsWith('-'))) {
          return const ApprovalCompletenessResult(
            isComplete: false,
            reason: 'diff_hunk_mismatch',
          );
        }
      }
    }

    return const ApprovalCompletenessResult(isComplete: true);
  }

  static bool _endsWithEllipsis(String value) =>
      value.endsWith(_ellipsis) || value.trimRight().endsWith(_ellipsis);

  static bool _isDiffStartLine(String line) =>
      unifiedDiffHunkPattern.hasMatch(line) ||
      line.startsWith('diff --git ') ||
      line.startsWith('--- ') ||
      line.startsWith('+++ ') ||
      line.startsWith('index ');

  static bool _startsWithDiffHeader(String text) =>
      unifiedDiffHunkPattern.hasMatch(text) ||
      text.startsWith('diff --git ') ||
      text.startsWith('--- ') ||
      text.startsWith('+++ ') ||
      text.startsWith('index ');

  static bool _containsUnifiedDiffHunk(String text) {
    for (final line in text.split('\n')) {
      if (unifiedDiffHunkPattern.hasMatch(line)) {
        return true;
      }
    }
    return false;
  }
}

class _DiffHunkHeader {
  const _DiffHunkHeader({
    required this.lineIndex,
    required this.oldCount,
    required this.newCount,
  });

  final int lineIndex;
  final int oldCount;
  final int newCount;
}
