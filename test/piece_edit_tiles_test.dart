// The piece menu's edit tiles (Edit ▸ Keywords… and the rest). Each tile
// closes the menu before its dialog opens, so the edit after the dialog must
// not use the menu's own ref: saving keywords from the old drawer failed
// with "Cannot use ref after the widget was disposed" (2026-12-01). The
// drawer stands in for the menu here: both are torn down on the first tap.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:violin_practice_companion/models/piece.dart';
import 'package:violin_practice_companion/models/piece_library.dart';
import 'package:violin_practice_companion/services/piece_display_prefs.dart';
import 'package:violin_practice_companion/services/piece_repository.dart';
import 'package:violin_practice_companion/services/providers.dart';
import 'package:violin_practice_companion/widgets/piece_actions.dart';

const _piece = Piece(
    id: 'ww', title: 'We Wish You', musicXmlAssetPath: 'a/ww.xml', sections: []);

class _Repo extends PieceRepository {
  @override
  bool isBundled(String id) => false;
}

/// In memory: records the tags instead of saving the library.
class _Library extends PieceLibraryNotifier {
  @override
  Future<PieceLibrary> build() async => const PieceLibrary(collections: [
        Collection(id: 'xmas', name: 'Christmas', pieceIds: [], ordered: false),
      ]);

  @override
  Future<void> setTags(String pieceId, Set<String> collectionIds) async {
    final l = state.value!;
    state = AsyncData(setPieceTags(l, pieceId: pieceId, collectionIds: collectionIds));
  }
}

class _Screen extends ConsumerWidget {
  const _Screen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(libraryProvider); // loaded, as on the real piece screen
    return Scaffold(
        key: const ValueKey('screen'),
        appBar: AppBar(),
        endDrawer: Drawer(
          child: Builder(
            builder: (_) => ListView(children: [
              PieceEditTile(
                  edit: PieceEdit.keywords,
                  host: context,
                  hostRef: ref,
                  piece: _piece,
                  onBeforeAct: () => Navigator.of(context).pop()),
            ]),
          ),
        ),
      );
  }
}

void main() {
  testWidgets('keywords set from the drawer are saved', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    late ProviderContainer container;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        pieceRepositoryProvider.overrideWithValue(_Repo()),
        libraryProvider.overrideWith(_Library.new),
      ],
      child: Builder(builder: (context) {
        container = ProviderScope.containerOf(context);
        return const MaterialApp(home: _Screen());
      }),
    ));
    await tester.pumpAndSettle();

    final scaffold =
        tester.state<ScaffoldState>(find.byKey(const ValueKey('screen')));
    scaffold.openEndDrawer();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('piece_edit_keywords')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('collection_checkbox_xmas')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('collection_checkbox_save')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not'), findsNothing);
    expect(container.read(pieceCollectionsProvider('ww')), {'xmas'});
  });
}
