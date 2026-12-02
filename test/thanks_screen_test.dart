import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/screens/settings_screen.dart';
import 'package:violin_practice_companion/services/bundled_licenses.dart';
import 'package:violin_practice_companion/services/piece_display_prefs.dart';

void main() {
  testWidgets('Settings opens with the privacy note and ends with Thanks, '
      'which links GitHub, thanks homr and reaches the licence page',
      (tester) async {
    tester.view.physicalSize = const Size(375 * 3, 667 * 3); // dev-iphone-se
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(sp)],
      child: const MaterialApp(home: SettingsScreen()),
    ));

    final note = find.byKey(const ValueKey('privacy_note'));
    expect(find.textContaining('entirely on your device. See the privacy policy',
        findRichText: true), findsOneWidget);
    expect(tester.getTopLeft(note).dy,
        lessThan(tester.getTopLeft(find.text('Appearance')).dy));

    // Thanks comes after the instruments. On an SE the header can scroll away
    // before Thanks comes into view, and the lazy list's offsets move as it
    // lays out, so: with the header on screen, Thanks is not built yet or is
    // below it; then scrolling on down reaches it.
    final entry = find.byKey(const ValueKey('thanks_entry'));
    await tester.scrollUntilVisible(find.text('Instrument'), 200);
    if (entry.evaluate().isNotEmpty) {
      expect(tester.getTopLeft(entry).dy,
          greaterThan(tester.getTopLeft(find.text('Instrument')).dy));
    }
    await tester.scrollUntilVisible(entry, 200);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();

    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('thanks_github')), findsOneWidget);
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('thanks_homr')), 200);
    expect(find.text('A special thank-you to homr'), findsOneWidget);
    expect(find.byKey(const ValueKey('thanks_homr')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('thanks_licenses')), 200);
    await tester.tap(find.byKey(const ValueKey('thanks_licenses')));
    await tester.pumpAndSettle();
    expect(find.byType(LicensePage), findsOneWidget);
  });

  test('every bundled licence exists, has text and is declared as an asset',
      () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    for (final (packages, asset) in [
      ...bundledLicenseAssets,
      (['Stringlings'], gplLicenseAsset),
    ]) {
      expect(File(asset).existsSync(), isTrue, reason: '$packages: $asset');
      expect(File(asset).readAsStringSync().trim(), isNotEmpty,
          reason: '$packages: $asset is empty');
      final dir = asset.substring(0, asset.lastIndexOf('/') + 1);
      expect(pubspec.contains('- $asset') || pubspec.contains('- $dir\n'),
          isTrue, reason: '$asset is not in pubspec.yaml assets');
    }
  });

  test('the licence registry carries Stringlings with the GPL, and every '
      'bundled notice',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    registerBundledLicenses();
    final names = <String>{};
    var own = '';
    await for (final e in LicenseRegistry.licenses) {
      names.addAll(e.packages);
      if (e.packages.contains('Stringlings')) {
        own = e.paragraphs.map((p) => p.text).join('\n');
      }
    }
    expect(names, containsAll(['Stringlings', 'homr', 'OpenSheetMusicDisplay',
        'abcjs', 'GeneralUser GS', 'Nunito', 'Petaluma Script', 'Verovio',
        'ONNX Runtime',
        'iOS libraries (CocoaPods)', 'Android libraries']));
    // The GPL travels with the app's own entry, not just a link to it.
    expect(own, contains('GNU GENERAL PUBLIC LICENSE'));
    expect(own, contains('TERMS AND CONDITIONS'));
  });
}
