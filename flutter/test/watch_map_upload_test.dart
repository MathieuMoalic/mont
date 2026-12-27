import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mont/src/api.dart' as api;
import 'package:mont/src/views/watch_maps_screen.dart';
import 'package:mont/src/watch_actions.dart';
import 'package:mont/src/watch_map_install_io.dart';
import 'package:mont/src/watch_map_upload.dart';
import 'package:shared_preferences/shared_preferences.dart';

const settings = (style: 'default', bufferKm: 1.0, overlapDegrees: 0.002);

List<int> zipWith(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((n, b) => archive.addFile(ArchiveFile(n, b.length, b)));
  return ZipEncoder().encode(archive)!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api.setAuthToken('token');
  });

  group('FTP upload', () {
    late List<String> uploads;
    late int failFrom;
    late int failures;

    setUp(() {
      uploads = [];
      failFrom = -1;
      failures = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('mont/watch_wifi'), (
            call,
          ) async {
            switch (call.method) {
              case 'ftpConnect':
                return 'ftp_1';
              case 'ftpUpload':
                if (uploads.length == failFrom && failures > 0) {
                  failures -= 1;
                  throw PlatformException(code: 'upload', message: 'dropped');
                }
                final args = call.arguments as Map;
                final bytes = File(args['localPath'] as String).lengthSync();
                uploads.add('${args['remotePath']} $bytes');
                return bytes;
            }
            return null;
          });
    });

    Future<List<String>> run() async {
      final done = <String>[];
      await WatchMapInstaller.uploadTiles(
        netId: 'net_1',
        host: 'h',
        port: 21,
        user: 'u',
        tiles: [
          for (var i = 1; i <= 3; i++) MapTile('11/1137/$i.img', [1, 2, i]),
        ],
        onUploaded: (t) async => done.add(t.name),
        log: (_) {},
        retryDelay: Duration.zero,
      );
      return done;
    }

    test('continues after a dropped connection', () async {
      failFrom = 1;
      failures = 2;
      expect(await run(), ['11/1137/1.img', '11/1137/2.img', '11/1137/3.img']);
      expect(uploads, [
        '/mnt/data/map/res/scl/11/1137/1.img 3',
        '/mnt/data/map/res/scl/11/1137/2.img 3',
        '/mnt/data/map/res/scl/11/1137/3.img 3',
      ]);
    });

    test('gives up after three failures in a row', () async {
      failFrom = 1;
      failures = 3;
      await expectLater(
        run(),
        throwsA(
          isA<Exception>().having(
            (e) => '$e',
            'text',
            contains('2 of 3 tiles left: dropped.'),
          ),
        ),
      );
      expect(uploads, hasLength(1));
    });
  });

  test('uploaded tiles are remembered until they change', () async {
    final tile = MapTile('11/1/2.img', [1, 2, 3]);
    expect((await UploadedTiles.load()).contains(tile), isFalse);
    await (await UploadedTiles.load()).add(tile);
    final loaded = await UploadedTiles.load();
    expect(loaded.contains(tile), isTrue);
    expect(loaded.contains(MapTile('11/1/2.img', [9])), isFalse);
    expect(await WatchMapInstaller.uploadedTiles(), {(1, 2)});
    await WatchMapInstaller.forgetUploadedTiles();
    expect((await UploadedTiles.load()).contains(tile), isFalse);
  });

  test('watch action results report what went wrong', () {
    expect(
      () => checkWatchActions({'status': 'fail', 'reason': 'watch_not_found'}),
      throwsA(isA<Exception>()),
    );
    final ok = <Object?>[];
    expect(
      () => checkWatchActions({
        'controls_results': [
          {'action': 'file_send(a)', 'status': 'ok'},
          {'action': 'ftp_start', 'status': 'timeout'},
        ],
      }, onOk: (r) => ok.add(r['action'])),
      throwsA(
        isA<Exception>().having((e) => '$e', 'text', contains('ftp_start')),
      ),
    );
    expect(ok, ['file_send(a)']);
  });

  group('build', () {
    late List<String> requests;
    late Map<String, dynamic>? job;

    setUp(() => requests = []);

    http.Client server() => MockClient((req) async {
      requests.add('${req.method} ${req.url.path}');
      if (req.method == 'POST') return http.Response('{"job_id":"j1"}', 200);
      if (req.url.path.endsWith('/download')) {
        return http.Response.bytes(
          zipWith({
            '11/1/2.img': [1],
          }),
          200,
        );
      }
      if (req.url.path == '/maps/ready') {
        return http.Response('{"ready":true}', 200);
      }
      final current = job;
      return current == null
          ? http.Response('Unknown job id', 404)
          : http.Response(jsonEncode(current), 200);
    });

    WatchMapUpload newUpload() =>
        WatchMapUpload(pollInterval: Duration.zero)
          ..pick((bytes: utf8.encode('<gpx/>'), name: 'Loop.gpx'));

    test('the ZIP can be saved more than once', () async {
      job = {'status': 'done', 'logs': <String>[]};
      await http.runWithClient(() async {
        final upload = newUpload();
        await upload.build(settings);
        expect(upload.error, isNull);
        expect(await upload.zip(), isNotNull);
        expect(await upload.zip(), isNotNull);
        expect(upload.hasBuild, isTrue);
      }, server);
      expect(requests.where((r) => r.endsWith('/download')), hasLength(1));
    });

    test('retrying a failed upload reuses the build', () async {
      job = {'status': 'done', 'logs': <String>[]};
      await http.runWithClient(() async {
        final upload = newUpload();
        for (var attempt = 0; attempt < 2; attempt++) {
          await upload.upload(settings);
          expect(upload.error, 'Log in again');
          expect(upload.busy, isFalse);
        }
        await upload.upload((
          style: 'default',
          bufferKm: 2.0,
          overlapDegrees: 0.002,
        ));
      }, server);
      expect(requests.where((r) => r.startsWith('POST')), hasLength(2));
      expect(requests.where((r) => r.endsWith('/download')), hasLength(2));
    });

    test('a failed build reports the server error', () async {
      job = {
        'status': 'error',
        'error': 'no disk',
        'logs': ['x'],
      };
      await http.runWithClient(() async {
        final upload = newUpload();
        await upload.build(settings);
        expect(upload.error, 'Building the map failed: no disk');
        expect(upload.busy, isFalse);
        expect(upload.hasBuild, isFalse);
      }, server);
    });

    test('a build the server forgot ends with an error', () async {
      job = null;
      await http.runWithClient(() async {
        final upload = newUpload();
        await upload.build(settings);
        expect(upload.error, contains('restarted'));
      }, server);
    });

    test('an area is built from its tiles', () async {
      job = {'status': 'done', 'logs': <String>[]};
      late String body;
      await http.runWithClient(
        () async {
          final upload = newUpload()..pickArea({(1137, 694), (1138, 694)});
          expect(upload.gpx, isNull);
          await upload.build(settings);
          expect(upload.error, isNull);
          expect(upload.hasBuild, isTrue);
          await upload.sendRoute();
          expect(upload.error, 'Pick a route first');
        },
        () => MockClient((req) async {
          if (req.method == 'POST') body = req.body;
          final answer = req.method == 'POST' ? {'job_id': 'j1'} : job;
          return http.Response(jsonEncode(answer), 200);
        }),
      );
      expect(body, contains('name="tiles"'));
      expect(body, contains('1137/694,1138/694'));
      expect(body, isNot(contains('name="file"')));
    });

    testWidgets('errors are visible without opening Advanced', (tester) async {
      job = {'status': 'error', 'error': 'no disk', 'logs': <String>[]};
      await http.runWithClient(() async {
        final upload = WatchMapUpload.instance
          ..pick((bytes: utf8.encode('<gpx/>'), name: 'Loop.gpx'));
        await tester.pumpWidget(const MaterialApp(home: WatchMapsScreen()));
        await tester.pumpAndSettle();
        await upload.build(settings);
        await tester.pumpAndSettle();
        expect(find.text('Loop.gpx'), findsOneWidget);
        expect(find.text('Building the map failed: no disk'), findsOneWidget);
      }, server);
    });
  });
}
