import 'package:flutter_test/flutter_test.dart';
import 'package:loom_ui_shell/loom.dart';
import 'package:loom_ui_shell/mock.dart';

class _SameNames extends MockLoom {
  @override
  Stream<List<RoomSummary>> rooms() => Stream.value([
    for (final id in ['!one:x', '!two:x'])
      RoomSummary(id: id, name: 'Alex', unread: BigInt.one, encrypted: true),
  ]);
}

void main() {
  test(
    'without identity metadata, equal display names stay separate',
    () async {
      final book = PeopleBook([], {}, {}, fromRooms: true);
      final rows = await book.inbox(_SameNames()).first;
      expect(
        rows.map((r) => r.contact.routes.single.roomId),
        unorderedEquals(['!one:x', '!two:x']),
      );
      expect(rows.map((r) => r.unread), [1, 1]);
    },
  );
  test('two rooms share one inbox row and timeline; a send uses only the selected room', () async {
    final s = MockLoom(), book = s.book;
    final p = book.contacts.firstWhere((p) => p.name == 'Inés Park');
    final chat = p.routes.firstWhere((r) => r.network == Network.chat),
        discord = p.routes.firstWhere((r) => r.network == Network.discord);
    final before = await book.conversation(s, p).first;
    expect(before.map((e) => e.roomId).toSet(), {chat.roomId, discord.roomId});
    expect(before.first.body, 'Did you see the listening room is open again?');
    expect(before.last.body, 'See you by the west doors.');
    await s.sendText(roomId: discord.roomId, body: 'Meet at ten.');
    final rows = await book.inbox(s).first;
    expect(
      rows.where((r) => r.contact.id == p.id).single.latest.roomId,
      discord.roomId,
    );
    expect((await book.conversation(s, p).first).last.body, 'Meet at ten.');
    expect(
      (await s.timeline(roomId: chat.roomId).first).where(
        (e) => e.body == 'Meet at ten.',
      ),
      isEmpty,
    );
  });
  test(
    'vector edits preserve unaffected rows and delete the replaced range',
    () async {
      final edits = Stream<ListEdit<int>>.fromIterable([
        (index: 0, remove: 0, insert: [1, 3, 4]),
        (index: 1, remove: 1, insert: [2, 3]),
        (index: 3, remove: 1, insert: []),
      ]);
      expect(await applyEdits(edits).toList(), [
        [1, 3, 4],
        [1, 2, 3, 4],
        [1, 2, 3],
      ]);
    },
  );
  test('preview code must match the active request', () async {
    final id = await beeperRequestCode(email: 'avery@example.org');
    await expectLater(
      beeperLogin(dataDir: 'preview', request: id, code: '999999'),
      throwsFormatException,
    );
    final s = await beeperLogin(
      dataDir: 'preview',
      request: id,
      code: '123456',
    );
    expect(await restoreSession(dataDir: 'preview'), same(s));
    await expectLater(
      beeperLogin(dataDir: 'preview', request: id, code: '123456'),
      throwsFormatException,
    );
  });
}
