import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/http/api.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/member.dart';
import 'package:PiliPlus/http/search.dart';
import 'package:PiliPlus/http/user.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/plugin/lazy_play_privacy/lazy_play_privacy_interceptor.dart';
import 'package:PiliPlus/plugin/lazy_play_privacy/lazy_play_privacy_plugin.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/accounts/account_manager/account_mgr.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

class _RecordingAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  Map<String, dynamic> Function(RequestOptions options)? responseBuilder;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final payload = responseBuilder?.call(options) ?? {'code': 0, 'data': {}};
    final bytes = utf8.encode(jsonEncode(payload));
    return ResponseBody.fromBytes(
      bytes,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory tempDir;
  late _RecordingAdapter adapter;
  late LoginAccount loginAccount;

  void expectAnonymous(RequestOptions req) {
    final cookie = (req.headers[HttpHeaders.cookieHeader] as String?) ?? '';
    expect(cookie, isNot(contains('SESSDATA=secret-session')));
    expect(cookie, isNot(contains('DedeUserID=999999')));
    expect(req.headers['x-bili-mid'], isNull);
    expect(req.headers['x-bili-aurora-eid'], isNull);
  }

  void expectLoggedIn(RequestOptions req) {
    final cookie = (req.headers[HttpHeaders.cookieHeader] as String?) ?? '';
    expect(cookie, contains('SESSDATA=secret-session'));
    expect(cookie, contains('DedeUserID=999999'));
    expect(req.headers['x-bili-mid'], '999999');
  }

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('piliplus-lazy-privacy-');
    Hive.init(tempDir.path);
    GStorage.regAdapter();
    GStorage.setting = await Hive.openBox('setting');
    GStorage.localCache = await Hive.openBox('localCache');
    GStorage.video = await Hive.openBox('video');
    Accounts.account = await Hive.openBox<LoginAccount>('account');

    // Seed WBI cache so WbiSign.makSign does not call /x/web-interface/nav
    await GStorage.localCache.put(
      LocalCacheKey.timeStamp,
      DateTime.now().millisecondsSinceEpoch,
    );
    await GStorage.localCache.put(
      LocalCacheKey.mixinKey,
      '0123456789abcdef0123456789abcdef',
    );
    await GStorage.setting.put(SettingBoxKey.enableHttp2, false);
    await GStorage.setting.put(SettingBoxKey.retryCount, 0);
    await GStorage.setting.put(SettingBoxKey.autoPlayEnable, false);
    await GStorage.setting.put(SettingBoxKey.lazyPlayPrivacy, true);

    adapter = _RecordingAdapter();
    Request();
    Request.dio.httpClientAdapter = adapter;
    Request.dio.interceptors.add(AccountManager());
    LazyPlayPrivacyPlugin.install();

    loginAccount = LoginAccount(
      cookieJar: BiliCookieJar.fromJson({
        'SESSDATA': 'secret-session',
        'DedeUserID': '999999',
        'bili_jct': 'csrf-token',
      }),
      accessKey: 'secret-access-key',
      refresh: 'secret-refresh',
      type: AccountType.values.toSet(),
    );
    for (final t in AccountType.values) {
      Accounts.accountMode[t.index] = loginAccount;
    }
  });

  setUp(() async {
    adapter.requests.clear();
    adapter.responseBuilder = null;
    LazyPlayPrivacyPlugin.resetAllForTest();
    await GStorage.setting.put(SettingBoxKey.autoPlayEnable, false);
    await GStorage.setting.put(SettingBoxKey.lazyPlayPrivacy, true);
  });

  tearDownAll(() async {
    LazyPlayPrivacyPlugin.resetAllForTest();
    await Hive.close();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  test('install is idempotent and inserts before AccountManager', () {
    LazyPlayPrivacyPlugin.install();
    final interceptors = Request.dio.interceptors;
    final pluginIndices = [
      for (var i = 0; i < interceptors.length; i++)
        if (interceptors[i] is LazyPlayPrivacyInterceptor) i,
    ];
    final accountMgrIdx = interceptors.indexWhere((e) => e is AccountManager);
    expect(pluginIndices.length, 1);
    expect(accountMgrIdx, greaterThan(pluginIndices.single));
  });

  test('when lazyPlayPrivacy is disabled all 7 endpoints stay logged in', () async {
    await GStorage.setting.put(SettingBoxKey.lazyPlayPrivacy, false);
    LazyPlayPrivacyPlugin.registerRawSession(
      heroTag: 'h-disabled',
      bvid: 'BV1xx411c7mD',
      aid: 12345,
      cid: 67890,
      epId: 1001,
      seasonId: 200,
    );

    adapter.responseBuilder = (req) {
      if (req.path == Api.videoIntro) {
        return {
          'code': 0,
          'data': {
            'bvid': 'BV1xx411c7mD',
            'aid': 12345,
            'title': 'test',
            'owner': {'mid': 555},
          },
        };
      }
      if (req.path == Api.relatedList || req.path == Api.videoTags) {
        return {'code': 0, 'data': []};
      }
      if (req.path == Api.onlineTotal) {
        return {'code': 0, 'data': {'total': '42'}};
      }
      if (req.path == Api.ab2c) {
        return {
          'code': 0,
          'data': [
            {'cid': 67890, 'page': 1, 'part': 'P1'},
          ],
        };
      }
      if (req.path == Api.pgcInfo) {
        return {'code': 0, 'result': {}};
      }
      return {'code': 0, 'data': {}};
    };

    await VideoHttp.videoIntro(bvid: 'BV1xx411c7mD');
    expectLoggedIn(adapter.requests.last);

    await VideoHttp.relatedVideoList(bvid: 'BV1xx411c7mD');
    expectLoggedIn(adapter.requests.last);

    await VideoHttp.onlineTotal(aid: 12345, bvid: 'BV1xx411c7mD', cid: 67890);
    expectLoggedIn(adapter.requests.last);

    await UserHttp.videoTags(bvid: 'BV1xx411c7mD', cid: 67890);
    expectLoggedIn(adapter.requests.last);

    await MemberHttp.memberCardInfo(mid: 555);
    expectLoggedIn(adapter.requests.last);

    await SearchHttp.ab2cWithDimension(bvid: 'BV1xx411c7mD');
    expectLoggedIn(adapter.requests.last);

    await SearchHttp.pgcInfo(epId: 1001, seasonId: 200);
    expectLoggedIn(adapter.requests.last);
  });

  test('pre-navigation applies global anonymous rules with retry fallback', () async {
    // videoIntro anonymous without active session
    adapter.responseBuilder = (_) => {
      'code': 0,
      'data': {'bvid': 'BV1preNav000', 'aid': 100, 'title': 'pre'},
    };
    final introRes = await VideoHttp.videoIntro(bvid: 'BV1preNav000');
    expect(introRes, isA<Success>());
    expectAnonymous(adapter.requests.last);

    // ab2c anonymous -> fails -> retries cleanly with logged-in account
    adapter.requests.clear();
    var ab2cAttempt = 0;
    adapter.responseBuilder = (_) {
      ab2cAttempt++;
      if (ab2cAttempt == 1) {
        return {'code': -404, 'message': 'restricted'};
      }
      return {
        'code': 0,
        'data': [
          {'cid': 333444, 'page': 1, 'part': 'P1'},
        ],
      };
    };
    final item = await SearchHttp.ab2cWithDimension(bvid: 'BV1preNav000');
    expect(item?.cid, 333444);
    expect(adapter.requests.length, 2);
    expectAnonymous(adapter.requests[0]);
    expectLoggedIn(adapter.requests[1]);

    // pgcInfo with epId -> anonymous -> fails -> retries with logged-in account
    adapter.requests.clear();
    var pgcAttempt = 0;
    adapter.responseBuilder = (_) {
      pgcAttempt++;
      if (pgcAttempt == 1) {
        return {'code': -404, 'message': 'restricted'};
      }
      return {'code': 0, 'result': {}};
    };
    final pgcRes = await SearchHttp.pgcInfo(epId: 1001);
    expect(pgcRes, isA<Success>());
    expect(adapter.requests.length, 2);
    expectAnonymous(adapter.requests[0]);
    expectLoggedIn(adapter.requests[1]);

    // pgcInfo with seasonId only (no epId) -> logged in directly
    adapter.requests.clear();
    adapter.responseBuilder = (_) => {'code': 0, 'result': {}};
    await SearchHttp.pgcInfo(seasonId: 200);
    expect(adapter.requests.length, 1);
    expectLoggedIn(adapter.requests.single);

    // memberCardInfo without matching unplayed session -> stays logged in
    adapter.requests.clear();
    adapter.responseBuilder = (_) => {'code': 0, 'data': {}};
    await MemberHttp.memberCardInfo(mid: 555);
    expect(adapter.requests.length, 1);
    expectLoggedIn(adapter.requests.single);
  });

  test('active unplayed session isolates public calls and tracks ownerMid/view sync', () async {
    final session = LazyPlayPrivacyPlugin.registerRawSession(
      heroTag: 'h-unplayed',
      bvid: 'BV1xx411c7mD',
      aid: 12345,
      cid: 67890,
      epId: 1001,
      seasonId: 200,
    );

    adapter.responseBuilder = (req) {
      if (req.path == Api.videoIntro) {
        return {
          'code': 0,
          'data': {
            'bvid': 'BV1xx411c7mD',
            'aid': 12345,
            'title': 'test',
            'owner': {'mid': 555},
          },
        };
      }
      if (req.path == Api.relatedList || req.path == Api.videoTags) {
        return {'code': 0, 'data': []};
      }
      if (req.path == Api.onlineTotal) {
        return {'code': 0, 'data': {'total': '42'}};
      }
      if (req.path == Api.ab2c) {
        return {
          'code': 0,
          'data': [
            {'cid': 67890, 'page': 1, 'part': 'P1'},
          ],
        };
      }
      if (req.path == Api.pgcInfo) {
        return {'code': 0, 'result': {}};
      }
      return {'code': 0, 'data': {}};
    };

    await VideoHttp.videoIntro(bvid: 'BV1xx411c7mD');
    expectAnonymous(adapter.requests.last);
    expect(session.needSyncViewOnPlay, isTrue);
    expect(session.ownerMid, 555);

    // Matching ownerMid uses anonymous account; unrelated mid stays logged in
    await MemberHttp.memberCardInfo(mid: 555);
    expectAnonymous(adapter.requests.last);
    await MemberHttp.memberCardInfo(mid: 777);
    expectLoggedIn(adapter.requests.last);

    await VideoHttp.relatedVideoList(bvid: 'BV1xx411c7mD');
    expectAnonymous(adapter.requests.last);

    await VideoHttp.onlineTotal(aid: 12345, bvid: 'BV1xx411c7mD', cid: 67890);
    expectAnonymous(adapter.requests.last);

    await UserHttp.videoTags(bvid: 'BV1xx411c7mD', cid: 67890);
    expectAnonymous(adapter.requests.last);

    await SearchHttp.ab2cWithDimension(bvid: 'BV1xx411c7mD');
    expectAnonymous(adapter.requests.last);

    await SearchHttp.pgcInfo(seasonId: 200, epId: 1001);
    expectAnonymous(adapter.requests.last);

    // Transition to playing syncs view once with logged-in account
    adapter.requests.clear();
    await LazyPlayPrivacyPlugin.syncViewOnPlayForTest(session);
    expect(session.needSyncViewOnPlay, isFalse);
    expect(adapter.requests.length, 1);
    expect(adapter.requests.single.path, Api.videoIntro);
    expectLoggedIn(adapter.requests.single);

    // Calling again does not re-sync
    adapter.requests.clear();
    await LazyPlayPrivacyPlugin.syncViewOnPlayForTest(session);
    expect(adapter.requests, isEmpty);

    // Subsequent requests for this now-playing session are all logged in
    await VideoHttp.videoIntro(bvid: 'BV1xx411c7mD');
    expectLoggedIn(adapter.requests.last);
    await VideoHttp.relatedVideoList(bvid: 'BV1xx411c7mD');
    expectLoggedIn(adapter.requests.last);
    await VideoHttp.onlineTotal(aid: 12345, bvid: 'BV1xx411c7mD', cid: 67890);
    expectLoggedIn(adapter.requests.last);
    await UserHttp.videoTags(bvid: 'BV1xx411c7mD', cid: 67890);
    expectLoggedIn(adapter.requests.last);
    await MemberHttp.memberCardInfo(mid: 555);
    expectLoggedIn(adapter.requests.last);
    await SearchHttp.ab2cWithDimension(bvid: 'BV1xx411c7mD');
    expectLoggedIn(adapter.requests.last);
  });

  test('zone scoping overrides global lookup for episode and season switches', () async {
    final playingSession = LazyPlayPrivacyPlugin.registerRawSession(
      heroTag: 'h-playing',
      bvid: 'BV1play000001',
      aid: 1,
      cid: 11,
      isPlaying: true,
    );
    final unplayedSession = LazyPlayPrivacyPlugin.registerRawSession(
      heroTag: 'h-unplayed',
      bvid: 'BV1unplay0001',
      aid: 2,
      cid: 22,
    );

    adapter.responseBuilder = (req) {
      if (req.path == Api.ab2c) {
        return {
          'code': 0,
          'data': [
            {'cid': 999, 'page': 1, 'part': 'P1'},
          ],
        };
      }
      return {'code': 0, 'result': {}};
    };

    // Playing session switching to an unknown bvid stays logged in directly
    await LazyPlayPrivacyPlugin.runWithRawSession(
      playingSession,
      () => SearchHttp.ab2cWithDimension(bvid: 'BV1other00001'),
    );
    expect(adapter.requests.length, 1);
    expectLoggedIn(adapter.requests.single);

    // Unplayed session switching to another bvid or season uses anonymous (with fallback)
    adapter.requests.clear();
    var attempts = 0;
    adapter.responseBuilder = (req) {
      if (req.path == Api.ab2c) {
        attempts++;
        if (attempts == 1) return {'code': -404};
        return {
          'code': 0,
          'data': [
            {'cid': 888, 'page': 1, 'part': 'P1'},
          ],
        };
      }
      return {'code': 0, 'result': {}};
    };

    final res = await LazyPlayPrivacyPlugin.runWithRawSession(
      unplayedSession,
      () => SearchHttp.ab2cWithDimension(bvid: 'BV1other00002'),
    );
    expect(res?.cid, 888);
    expect(adapter.requests.length, 2);
    expectAnonymous(adapter.requests[0]);
    expectLoggedIn(adapter.requests[1]);

    adapter.requests.clear();
    await LazyPlayPrivacyPlugin.runWithRawSession(
      unplayedSession,
      () => SearchHttp.pgcInfo(seasonId: 9999),
    );
    expect(adapter.requests.length, 1);
    expectAnonymous(adapter.requests.single);
  });

  test('unregisterSession restores logged-in behavior for ownerMid', () async {
    final session = LazyPlayPrivacyPlugin.registerRawSession(
      heroTag: 'h-temp',
      bvid: 'BV1temp000001',
      aid: 55,
      cid: 66,
    )..ownerMid = 555;

    adapter.responseBuilder = (_) => {'code': 0, 'data': {}};

    await MemberHttp.memberCardInfo(mid: 555);
    expectAnonymous(adapter.requests.last);

    LazyPlayPrivacyPlugin.unregisterSession(session.heroTag);

    await MemberHttp.memberCardInfo(mid: 555);
    expectLoggedIn(adapter.requests.last);
  });
}
