import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/utils/approval_completeness.dart';

void main() {
  group('ApprovalCompleteness (Plan B2 fail-closed client verification)', () {
    test('accepts small complete command', () {
      final result = ApprovalCompleteness.evaluate(
        kind: 'command',
        title: 'Run Flutter tests',
        fullContent: 'flutter test test/approval_completeness_test.dart',
      );
      expect(result.isComplete, isTrue);
      expect(result.reason, isNull);
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'command',
          title: 'Run Flutter tests',
          fullContent: 'flutter test test/approval_completeness_test.dart',
        ),
        isTrue,
      );
    });

    test('rejects empty or whitespace-only title or fullContent', () {
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'command',
          title: '   ',
          fullContent: 'echo ok',
        ),
        isFalse,
      );
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'command',
          title: 'Run cmd',
          fullContent: '\n\t  ',
        ),
        isFalse,
      );
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: '',
          fullContent: '@@ -1,1 +1,1 @@\n-a\n+b\n',
        ),
        isFalse,
      );
    });

    test('accepts small valid file_edit unified diff (pure diff and path-header diff)',
        () {
      const pureDiff = '''
--- a/lib/main.dart
+++ b/lib/main.dart
@@ -1,3 +1,3 @@
 void main() {
-  print('old');
+  print('new');
 }
''';
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Edit lib/main.dart',
          fullContent: pureDiff,
        ),
        isTrue,
      );

      const headerPlusDiff = '''
lib/main.dart
@@ -1,3 +1,4 @@
 void main() {
-  print('old');
+  print('new');
+  print('extra');
 }
''';
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Edit lib/main.dart',
          fullContent: headerPlusDiff,
        ),
        isTrue,
      );
    });

    test('accepts CRLF line endings and skips "\\ No newline at end of file"',
        () {
      const crlfDiff =
          '--- a/foo.txt\r\n'
          '+++ b/foo.txt\r\n'
          '@@ -1,2 +1,2 @@\r\n'
          ' keep\r\n'
          '-old\r\n'
          '\\ No newline at end of file\r\n'
          '+new\r\n'
          '\\ No newline at end of file\r\n';

      final result = ApprovalCompleteness.evaluate(
        kind: 'file_edit',
        title: 'Update foo.txt',
        fullContent: crlfDiff,
      );
      expect(result.isComplete, isTrue);
    });

    test('handles omitted ,count (defaults to 1 line) accurately', () {
      const validOmittedBoth = '@@ -1 +1 @@\n-old\n+new\n';
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Single line edit',
          fullContent: validOmittedBoth,
        ),
        isTrue,
      );

      const validOmittedOld = '@@ -5 +5,2 @@\n-old\n+new1\n+new2\n';
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Single old line',
          fullContent: validOmittedOld,
        ),
        isTrue,
      );

      const mismatchOmitted = '@@ -1 +1 @@\n-old1\n-old2\n+new\n';
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Mismatched omitted count',
          fullContent: mismatchOmitted,
        ),
        isFalse,
      );
    });

    test('rejects file_edit with 2001-char ellipsis-truncated diff or trailing ellipsis',
        () {
      final truncatedDiff =
          '@@ -1,40 +1,40 @@\n${'x' * 1982}\u2026';
      expect(truncatedDiff.length, greaterThanOrEqualTo(2000));
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Large diff',
          fullContent: truncatedDiff,
        ),
        isFalse,
      );

      // Trailing whitespace after ellipsis still fails closed.
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'command',
          title: 'Truncated title\u2026   ',
          fullContent: 'echo ok',
        ),
        isFalse,
      );
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'command',
          title: 'Short title',
          fullContent: 'echo long command\u2026\n  ',
        ),
        isFalse,
      );
    });

    test('rejects hunk line count mismatch and illegal ellipsis line inside hunk',
        () {
      const shortOldCount = '''
@@ -1,4 +1,3 @@
 ctx1
-removed
+added
 ctx2
''';
      expect(
        ApprovalCompleteness.evaluate(
          kind: 'file_edit',
          title: 'Short old lines',
          fullContent: shortOldCount,
        ).isComplete,
        isFalse,
      );

      const shortNewCount = '''
@@ -1,2 +1,4 @@
 ctx1
-removed
+added
''';
      expect(
        ApprovalCompleteness.evaluate(
          kind: 'file_edit',
          title: 'Short new lines',
          fullContent: shortNewCount,
        ).isComplete,
        isFalse,
      );

      const hunkWithEllipsisLine = '''
@@ -1,2 +1,2 @@
-old
+new
\u2026
''';
      expect(
        ApprovalCompleteness.evaluate(
          kind: 'file_edit',
          title: 'Ellipsis inside hunk',
          fullContent: hunkWithEllipsisLine,
        ).isComplete,
        isFalse,
      );

      const secondHunkTruncated = '''
@@ -1,2 +1,2 @@
 a
-b
+c
@@ -10,3 +10,3 @@
 x
-y
''';
      expect(
        ApprovalCompleteness.evaluate(
          kind: 'file_edit',
          title: 'Second hunk truncated',
          fullContent: secondHunkTruncated,
        ).isComplete,
        isFalse,
      );
    });

    test('rejects file_edit missing any @@ hunk header', () {
      const noHunk = 'Edited lib/main.dart to add logging\n-old\n+new\n';
      final result = ApprovalCompleteness.evaluate(
        kind: 'file_edit',
        title: 'Edit without hunk header',
        fullContent: noHunk,
      );
      expect(result.isComplete, isFalse);
      expect(result.reason, 'missing_diff_hunk');
    });

    test('enforces strict >= 2000 character boundary for command and file_edit',
        () {
      // Command: 1999 passes, 2000 fails.
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'command',
          title: 'T' * 1999,
          fullContent: 'C' * 1999,
        ),
        isTrue,
      );
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'command',
          title: 'T' * 2000,
          fullContent: 'echo ok',
        ),
        isFalse,
      );
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'command',
          title: 'Run cmd',
          fullContent: 'C' * 2000,
        ),
        isFalse,
      );

      // file_edit: title >= 2000 fails; detailPortion 1999 passes, 2000 fails.
      const prefix = '@@ -1,1 +1,1 @@\n-a\n+';
      final exact1999Diff = '$prefix${'b' * (1999 - prefix.length)}';
      expect(exact1999Diff.length, 1999);
      final exact2000Diff = '$prefix${'b' * (2000 - prefix.length)}';
      expect(exact2000Diff.length, 2000);

      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'T' * 2000,
          fullContent: '@@ -1,1 +1,1 @@\n-a\n+b',
        ),
        isFalse,
      );
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Exact 1999 pure diff',
          fullContent: exact1999Diff,
        ),
        isTrue,
      );
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Exact 2000 pure diff',
          fullContent: exact2000Diff,
        ),
        isFalse,
      );

      // file_edit with path header line: detailPortion excludes the first header line.
      final headerPlus1999Diff = 'lib/some/very_long_path.dart\n$exact1999Diff';
      expect(headerPlus1999Diff.length, greaterThan(2000));
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Header + 1999 diff',
          fullContent: headerPlus1999Diff,
        ),
        isTrue,
      );
      final headerPlus2000Diff = 'lib/some/very_long_path.dart\n$exact2000Diff';
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Header + 2000 diff',
          fullContent: headerPlus2000Diff,
        ),
        isFalse,
      );
    });

    test('supports multi-file unified diff and blocks non-eligible kinds from Allow',
        () {
      const multiFileDiff = '''
diff --git a/a.dart b/a.dart
--- a/a.dart
+++ b/a.dart
@@ -1,2 +1,2 @@
 a
-b
+c
diff --git a/b.dart b/b.dart
--- a/b.dart
+++ b/b.dart
@@ -1 +1,2 @@
-x
+y
+z
''';
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Multi-file edit',
          fullContent: multiFileDiff,
        ),
        isTrue,
      );

      expect(ApprovalCompleteness.isAllowEligibleKind('command'), isTrue);
      expect(ApprovalCompleteness.isAllowEligibleKind('file_edit'), isTrue);
      expect(ApprovalCompleteness.isAllowEligibleKind('other'), isFalse);
      expect(ApprovalCompleteness.isAllowEligibleKind('unknown'), isFalse);

      expect(
        ApprovalCompleteness.canAllow(
          allowedActions: const <String>['allow', 'deny'],
          kind: 'other',
          serverContentComplete: true,
          localCompletenessOk: true,
          hashValid: true,
        ),
        isFalse,
      );
      expect(
        ApprovalCompleteness.canAllow(
          allowedActions: const <String>['allow', 'deny'],
          kind: 'command',
          serverContentComplete: true,
          localCompletenessOk: false,
          hashValid: true,
        ),
        isFalse,
      );
      expect(
        ApprovalCompleteness.canAllow(
          allowedActions: const <String>['allow', 'deny'],
          kind: 'file_edit',
          serverContentComplete: true,
          localCompletenessOk: true,
          hashValid: true,
        ),
        isTrue,
      );
    });

    test(
        'accepts Orca multi-hunk file_edit separated by repeated file path headers and blank lines, and rejects truncated or corrupted variants',
        () {
      const orcaMultiHunkDiff =
          'C:\\work\\sample\\small.txt\n'
          'C:\\work\\sample\\small.txt\n'
          '\n'
          'C:\\work\\sample\\small.txt\n'
          '@@ -1,1 +1,1 @@\n'
          '-B2_SMALL_LINE_3: original content alpha beta\n'
          '\\ No newline at end of file\n'
          '+B2_SMALL_LINE_3: allowed via desk-console mobile B2 [OK]\n'
          '\\ No newline at end of file\n'
          '\n'
          'C:\\work\\sample\\small.txt\n'
          '@@ -1,1 +1,1 @@\n'
          '-B2_SMALL_LINE_4: original content alpha beta\n'
          '\\ No newline at end of file\n'
          '+B2_SMALL_LINE_4: small file edit verified [OK]\n'
          '\\ No newline at end of file';

      final validResult = ApprovalCompleteness.evaluate(
        kind: 'file_edit',
        title: 'Edit C:\\work\\sample\\small.txt',
        fullContent: orcaMultiHunkDiff,
      );
      expect(validResult.isComplete, isTrue);
      expect(validResult.reason, isNull);

      // Variant 1: second hunk missing its `+` line -> must fail closed.
      const secondHunkMissingLine =
          'C:\\work\\sample\\small.txt\n'
          'C:\\work\\sample\\small.txt\n'
          '\n'
          'C:\\work\\sample\\small.txt\n'
          '@@ -1,1 +1,1 @@\n'
          '-B2_SMALL_LINE_3: original content alpha beta\n'
          '\\ No newline at end of file\n'
          '+B2_SMALL_LINE_3: allowed via desk-console mobile B2 [OK]\n'
          '\\ No newline at end of file\n'
          '\n'
          'C:\\work\\sample\\small.txt\n'
          '@@ -1,1 +1,1 @@\n'
          '-B2_SMALL_LINE_4: original content alpha beta\n'
          '\\ No newline at end of file';
      final missingLineResult = ApprovalCompleteness.evaluate(
        kind: 'file_edit',
        title: 'Edit C:\\work\\sample\\small.txt',
        fullContent: secondHunkMissingLine,
      );
      expect(missingLineResult.isComplete, isFalse);
      expect(missingLineResult.reason, 'diff_hunk_mismatch');

      // Variant 2: second hunk truncated with ellipsis -> must fail closed.
      const secondHunkEllipsis =
          'C:\\work\\sample\\small.txt\n'
          'C:\\work\\sample\\small.txt\n'
          '\n'
          'C:\\work\\sample\\small.txt\n'
          '@@ -1,1 +1,1 @@\n'
          '-B2_SMALL_LINE_3: original content alpha beta\n'
          '\\ No newline at end of file\n'
          '+B2_SMALL_LINE_3: allowed via desk-console mobile B2 [OK]\n'
          '\\ No newline at end of file\n'
          '\n'
          'C:\\work\\sample\\small.txt\n'
          '@@ -1,1 +1,1 @@\n'
          '-B2_SMALL_LINE_4: original content alpha beta\n'
          '+B2_SMALL_LINE_4: small file edit verified\u2026';
      expect(
        ApprovalCompleteness.isLocallyComplete(
          kind: 'file_edit',
          title: 'Edit C:\\work\\sample\\small.txt',
          fullContent: secondHunkEllipsis,
        ),
        isFalse,
      );

      // Variant 3: unfinished hunk interrupted by an unexpected path/non-diff line -> must fail closed.
      const midHunkInterrupted =
          'C:\\work\\sample\\small.txt\n'
          '@@ -1,2 +1,2 @@\n'
          '-B2_SMALL_LINE_3: original content alpha beta\n'
          'C:\\work\\sample\\small.txt\n'
          '-B2_SMALL_LINE_4: original content alpha beta\n'
          '+B2_SMALL_LINE_3: updated\n'
          '+B2_SMALL_LINE_4: updated';
      final interruptedResult = ApprovalCompleteness.evaluate(
        kind: 'file_edit',
        title: 'Edit C:\\work\\sample\\small.txt',
        fullContent: midHunkInterrupted,
      );
      expect(interruptedResult.isComplete, isFalse);
      expect(interruptedResult.reason, 'diff_hunk_mismatch');

      // Variant 4: orphaned diff lines after blank separator without new @@ header -> must fail closed.
      const orphanedLinesAfterHunk =
          'C:\\work\\sample\\small.txt\n'
          '@@ -1,1 +1,1 @@\n'
          '-B2_SMALL_LINE_3: old\n'
          '+B2_SMALL_LINE_3: new\n'
          '\n'
          '-B2_SMALL_LINE_4: orphan old\n'
          '+B2_SMALL_LINE_4: orphan new';
      final orphanResult = ApprovalCompleteness.evaluate(
        kind: 'file_edit',
        title: 'Edit C:\\work\\sample\\small.txt',
        fullContent: orphanedLinesAfterHunk,
      );
      expect(orphanResult.isComplete, isFalse);
      expect(orphanResult.reason, 'diff_hunk_mismatch');
    });
  });
}
