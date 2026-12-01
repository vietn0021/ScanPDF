import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:scanpdf/account.dart';
import 'package:scanpdf/online/api_client.dart';
import 'package:scanpdf/online/documents.dart';
import 'package:scanpdf/online/session_store.dart';
import 'package:scanpdf/scan_data.dart';
import 'package:scanpdf/text_export.dart';
import 'package:shared_preferences/shared_preferences.dart';

const a = '11111111-1111-4111-8111-111111111111';
const b = '22222222-2222-4222-8222-222222222222';
final base = Uri.parse('https://test.example/v1');

http.Response tokens(String user, String token, {bool expired = false}) =>
    http.Response(
      jsonEncode({
        'user': {'id': user, 'email': '$user@example.com'},
        'access_token': token,
        'refresh_token': 'refresh-$token',
        'expires_at':
            DateTime.now().millisecondsSinceEpoch ~/ 1000 +
            (expired ? -60 : 600),
      }),
      200,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'multi-page OCR retries a limited page and exports edits in order',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 930);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final uploads = <int>[];
      final loaded = <int>[];
      final session = OnlineSession(
        ScanApi(
          base,
          client: MockClient((request) async {
            if (request.url.path.endsWith('/login')) return tokens(a, 'access');
            expect(request.url.path, '/v1/ocr');
            final page = request.bodyBytes.last;
            uploads.add(page);
            if (page == 2 && uploads.length == 2) {
              return http.Response('{}', 429, headers: {'retry-after': '2'});
            }
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'lines': [
                    [page == 1 ? 'Mở đầu' : 'Nội dung', 0.1, 0.1, 0.8, 0.2],
                  ],
                }),
              ),
              200,
            );
          }),
        ),
      );
      await session.login('a@example.com', 'test', remember: false);
      final store = ScanStore(
        await SharedPreferences.getInstance(),
        inMemory: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: TextExportScreen(
            pageCount: 2,
            loadPage: (index, {required maxSide, required quality}) async {
              loaded.add(index);
              return Uint8List.fromList([0xff, 0xd8, index + 1]);
            },
            session: session,
            store: store,
            owner: session.owner!,
          ),
        ),
      );

      await tester.tap(find.text('Nhận dạng chữ'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(loaded, isEmpty);
      await tester.tap(find.text('Gửi để đọc chữ'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(uploads, [1, 2]);
      expect(find.textContaining('Tự đọc tiếp'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(loaded, [0, 1]);
      expect(uploads, [1, 2, 2]);

      await tester.tap(find.text('Trang 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Trang 2').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('text-1')),
        'Đã soát chữ',
      );
      final italic = find.byTooltip('In nghiêng');
      await tester.ensureVisible(italic);
      await tester.tap(italic);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Xuất Word'));
      await tester.pumpAndSettle();
      final editor = tester.widget<EditableText>(find.byType(EditableText));
      expect(editor.focusNode.hasFocus, isFalse);

      final saved = store.list(session.owner!).single;
      expect(saved.isWord, isTrue);
      final bytes = await store.document(session.owner!, saved);
      final xml = ZipDecoder().decodeBytes(bytes).findFile('word/document.xml');
      final body = utf8.decode(xml!.content as List<int>);
      expect(body, contains('Mở đầu'));
      expect(body, contains('<w:i/>'));
      expect(body.indexOf('Đã soát chữ'), greaterThan(body.indexOf('Mở đầu')));
      expect(body, isNot(contains('Nội dung')));
    },
  );

  testWidgets('online registration signs in the new account directly', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 930);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final requests = <String>[];
    const email = 'new@example.org';
    const password = 'ScanPdf123!';
    final session = OnlineSession(
      ScanApi(
        base,
        client: MockClient((request) async {
          requests.add(request.url.path);
          expect(jsonDecode(request.body), {
            'email': email,
            'password': password,
          });
          return request.url.path.endsWith('/register')
              ? http.Response('{}', 202)
              : tokens(a, 'access');
        }),
      ),
    );
    var signedIn = false;
    await tester.pumpWidget(
      MaterialApp(
        home: AuthScreen(
          online: session,
          onOnlineLogin: () => signedIn = true,
          onSignIn: (_, {required remember, name}) async =>
              fail('Online registration used the local account flow'),
        ),
      ),
    );
    final create = find.text('Tạo tài khoản');
    await tester.ensureVisible(create);
    await tester.tap(create);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Email'), email);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Mật khẩu'),
      password,
    );
    final repeat = find.widgetWithText(TextFormField, 'Xác nhận mật khẩu');
    await tester.ensureVisible(repeat);
    await tester.enterText(repeat, password);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final submit = find.text('Đăng ký');
    await tester.ensureVisible(submit);
    await tester.pumpAndSettle();
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(requests, ['/v1/auth/register', '/v1/auth/login']);
    expect(session.owner, 'auth:$a');
    expect(signedIn, isTrue);
  });

  test('changes password through the authenticated API', () async {
    var changed = false;
    final session = OnlineSession(
      ScanApi(
        base,
        client: MockClient((request) async {
          if (request.url.path.endsWith('/login')) return tokens(a, 'access');
          expect(request.method, 'POST');
          expect(request.url.path, '/v1/auth/password');
          expect(request.headers['authorization'], 'Bearer access');
          expect(jsonDecode(request.body), {
            'current_password': 'OldExample1!',
            'new_password': 'NewExample2!',
          });
          changed = true;
          return http.Response('', 204);
        }),
      ),
    );
    await session.login('a@example.com', 'test', remember: false);
    await session.changePassword('OldExample1!', 'NewExample2!');
    expect(changed, isTrue);
    expect(session.owner, 'auth:$a');
  });

  test('opens a remembered local library before contacting the API', () async {
    var requests = 0;
    final api = ScanApi(
      base,
      client: MockClient((request) async {
        requests++;
        if (request.url.path.endsWith('login')) return tokens(a, 'access');
        throw http.ClientException('offline');
      }),
    );
    await OnlineSession(api).login('a@example.com', 'test', remember: true);
    final restored = OnlineSession(api);
    await restored.restore();
    expect(restored.owner, 'auth:$a');
    expect(requests, 1);
    await expectLater(
      restored.authorized((token) async => token),
      throwsA(isA<ApiFailure>()),
    );
    expect(requests, 2);
    expect(restored.owner, 'auth:$a');
  });

  test(
    'refreshes once for simultaneous requests and stores only the rotated refresh token',
    () async {
      var refreshed = 0;
      final session = OnlineSession(
        ScanApi(
          base,
          client: MockClient((request) async {
            if (request.url.path.endsWith('login')) {
              return tokens(a, 'expired', expired: true);
            }
            refreshed++;
            expect(
              jsonDecode(request.body)['refresh_token'],
              'refresh-expired',
            );
            return tokens(a, 'next');
          }),
        ),
      );
      await session.login('a@example.com', 'test', remember: true);
      final results = await Future.wait(
        List.generate(3, (_) => session.authorized((token) async => token)),
      );
      expect(results, ['next', 'next', 'next']);
      expect(refreshed, 1);
      final data = jsonDecode(
        (await const FlutterSecureStorage().read(
          key: OnlineSession.storageKey,
        ))!,
      );
      expect(data['refresh'], 'refresh-next');
      expect(data.containsKey('access_token'), isFalse);
    },
  );

  test(
    'offline logout clears access and rejects a previous account response',
    () async {
      final inFlight = Completer<String>();
      final started = Completer<void>();
      final session = OnlineSession(
        ScanApi(
          base,
          client: MockClient((request) async {
            if (request.url.path.endsWith('login')) {
              return tokens(
                request.body.contains('b@example.com') ? b : a,
                'access',
              );
            }
            throw http.ClientException('offline');
          }),
        ),
      );
      await session.login('a@example.com', 'test', remember: true);
      final request = session.authorized((token) {
        started.complete();
        return inFlight.future;
      });
      final rejection = expectLater(request, throwsA(isA<ApiFailure>()));
      await started.future;
      expect(await session.logout(), isFalse);
      expect(session.owner, isNull);
      expect(
        await const FlutterSecureStorage().read(key: OnlineSession.storageKey),
        isNull,
      );
      await session.login('b@example.com', 'test', remember: false);
      expect(session.owner, 'auth:$b');
      inFlight.complete('private data');
      await rejection;
    },
  );

  testWidgets(
    'upload retries with the same ID after rebuilding and preserves local PDF',
    (tester) async {
      final keys = <String>[];
      final session = OnlineSession(
        ScanApi(
          base,
          client: MockClient((request) async {
            if (request.url.path.endsWith('login')) return tokens(a, 'access');
            keys.add(request.headers['idempotency-key']!);
            if (keys.length == 1) throw http.ClientException('offline');
            return http.Response('{"id":"cloud-1"}', 201);
          }),
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      final store = ScanStore(prefs, inMemory: true);
      final bytes = Uint8List.fromList([1, 2, 3]);
      const owner = 'auth:$a';
      final doc = await store.save(owner, 'Tai lieu', [bytes], bytes);
      await session.login('a@example.com', 'test', remember: false);
      Widget page(Key key) => MaterialApp(
        home: Scaffold(
          body: UploadControls(
            key: key,
            session: session,
            owner: owner,
            store: store,
            doc: doc,
          ),
        ),
      );
      await tester.pumpWidget(page(const ValueKey(1)));
      await tester.tap(find.text('Lưu trực tuyến'));
      await tester.pumpAndSettle();
      expect(find.text('Thử tải lại'), findsOneWidget);
      expect(await store.pdf(owner, doc), bytes);
      await tester.pumpWidget(page(const ValueKey(2)));
      await tester.tap(find.text('Lưu trực tuyến'));
      await tester.pumpAndSettle();
      expect(find.text('Đã lưu trực tuyến'), findsOneWidget);
      expect(keys, hasLength(2));
      expect(keys.last, keys.first);
      expect(
        prefs.getString('scanpdf.upload.$owner.${doc.id}.cloudId'),
        'cloud-1',
      );
      expect(store.list('auth:$b'), isEmpty);
      expect(await store.pdf(owner, doc), bytes);
    },
  );

  testWidgets('cloud delete clears only the matching owner and upload ticket', (
    tester,
  ) async {
    const owner = 'auth:$a';
    const key = 'scanpdf.upload.$owner.local-1';
    const other = 'scanpdf.upload.auth:$b.local-2';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(key, ['ticket', 'Tai lieu.pdf']);
    await prefs.setBool('$key.ready', true);
    await prefs.setString('$key.cloudId', 'cloud-1');
    await prefs.setString('$other.cloudId', 'cloud-1');
    var deletes = 0;
    final session = OnlineSession(
      ScanApi(
        base,
        client: MockClient((request) async {
          if (request.url.path.endsWith('login')) return tokens(a, 'access');
          if (request.method == 'DELETE') {
            expect(request.url.path, '/v1/documents/cloud-1');
            deletes++;
            return http.Response('', 204);
          }
          return http.Response(
            '{"items":[{"id":"cloud-1","filename":"Tai lieu.pdf","page_count":1,"byte_size":3}],"next_cursor":null}',
            200,
          );
        }),
      ),
    );
    await session.login('a@example.com', 'test', remember: false);
    await tester.pumpWidget(
      MaterialApp(
        home: CloudLibrary(session: session, owner: owner),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Xóa PDF trực tuyến'));
    await tester.pumpAndSettle();
    expect(deletes, 0);
    await tester.tap(find.text('Xóa'));
    await tester.pumpAndSettle();
    expect(deletes, 1);
    expect(find.text('Tai lieu.pdf'), findsNothing);
    expect(prefs.containsKey(key), isFalse);
    expect(prefs.containsKey('$key.ready'), isFalse);
    expect(prefs.containsKey('$key.cloudId'), isFalse);
    expect(prefs.getString('$other.cloudId'), 'cloud-1');
  });

  testWidgets('demo account does not get online upload access', (tester) async {
    final session = OnlineSession(
      ScanApi(base, client: MockClient((_) async => tokens(a, 'access'))),
    );
    await session.login('a@example.com', 'test', remember: false);
    await tester.pumpWidget(
      MaterialApp(
        home: OnlineScope(
          session: session,
          child: Builder(
            builder: (context) => Text(
              accountSession(context, 'demo@scanpdf.local') == null
                  ? 'demo only'
                  : 'online',
            ),
          ),
        ),
      ),
    );
    expect(find.text('demo only'), findsOneWidget);
  });
}
