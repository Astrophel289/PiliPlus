import 'dart:io';

import 'package:PiliPlus/http/api.dart';
import 'package:PiliPlus/plugin/lazy_play_privacy/lazy_play_privacy_plugin.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:dio/dio.dart';

class LazyPlayPrivacyInterceptor extends Interceptor {
  LazyPlayPrivacyInterceptor(this._dio);

  final Dio _dio;

  static const String _retryableKey = '_lazyPlayPrivacyRetryable';
  static const String _originalHeadersKey = '_lazyPlayPrivacyOriginalHeaders';

  static int? _asInt(dynamic value) {
    if (value is int) return value;
    if (value == null) return null;
    return int.tryParse(value.toString());
  }

  static String? _asNonEmptyString(dynamic value) {
    if (value == null) return null;
    final str = value.toString();
    return str.isEmpty ? null : str;
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (!LazyPlayPrivacyPlugin.isEnabled) {
      return handler.next(options);
    }
    if (options.extra['account'] != null) {
      return handler.next(options);
    }
    if (options.extra[LazyPlayPrivacyPlugin.bypassExtraKey] == true ||
        LazyPlayPrivacyPlugin.isBypassedInCurrentZone) {
      return handler.next(options);
    }

    final path = options.path;
    final query = options.queryParameters;
    final bvid = _asNonEmptyString(query['bvid']);
    final aid = _asInt(query['aid']);
    final cid = _asInt(query['cid']);
    final epId = _asInt(query['ep_id']);
    final seasonId = _asInt(query['season_id']);

    bool shouldAnonymize = false;
    bool retryable = false;

    switch (path) {
      case Api.videoIntro:
      case Api.relatedList:
        final session =
            LazyPlayPrivacyPlugin.scopedSession ??
            LazyPlayPrivacyPlugin.findSessionByVideo(bvid: bvid);
        shouldAnonymize = session != null
            ? session.isUnplayed
            : LazyPlayPrivacyPlugin.shouldUseGlobalAnonymous;
      case Api.onlineTotal:
        final session =
            LazyPlayPrivacyPlugin.scopedSession ??
            LazyPlayPrivacyPlugin.findSessionByVideo(
              bvid: bvid,
              aid: aid,
              cid: cid,
            );
        shouldAnonymize = session != null
            ? session.isUnplayed
            : LazyPlayPrivacyPlugin.shouldUseGlobalAnonymous;
      case Api.videoTags:
        final session =
            LazyPlayPrivacyPlugin.scopedSession ??
            LazyPlayPrivacyPlugin.findSessionByVideo(bvid: bvid, cid: cid);
        shouldAnonymize = session != null
            ? session.isUnplayed
            : LazyPlayPrivacyPlugin.shouldUseGlobalAnonymous;
      case Api.memberCardInfo:
        final mid = _asInt(query['mid']);
        final session =
            LazyPlayPrivacyPlugin.scopedSession ??
            (mid != null
                ? LazyPlayPrivacyPlugin.findUnplayedSessionByOwnerMid(mid)
                : null);
        shouldAnonymize = session != null && session.isUnplayed;
      case Api.ab2c:
        final session =
            LazyPlayPrivacyPlugin.scopedSession ??
            LazyPlayPrivacyPlugin.findSessionByVideo(bvid: bvid, aid: aid);
        shouldAnonymize = session != null
            ? session.isUnplayed
            : LazyPlayPrivacyPlugin.shouldUseGlobalAnonymous;
        retryable = true;
      case Api.pgcInfo:
        final session =
            LazyPlayPrivacyPlugin.scopedSession ??
            LazyPlayPrivacyPlugin.findSessionByPgc(
              epId: epId,
              seasonId: seasonId,
            );
        shouldAnonymize = session != null
            ? session.isUnplayed
            : (LazyPlayPrivacyPlugin.shouldUseGlobalAnonymous &&
                  query['ep_id'] != null);
        retryable = true;
      default:
        return handler.next(options);
    }

    if (shouldAnonymize) {
      if (retryable) {
        options.extra[_originalHeadersKey] = Map<String, dynamic>.from(
          options.headers,
        );
        options.extra[_retryableKey] = true;
      }
      options.extra['account'] = AnonymousAccount();
      options.extra[LazyPlayPrivacyPlugin.anonymizedExtraKey] = true;
    }

    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final req = response.requestOptions;
    if (req.extra[LazyPlayPrivacyPlugin.anonymizedExtraKey] == true) {
      if (req.path == Api.videoIntro) {
        if (response.data case final Map resMap when resMap['code'] == 0) {
          final data = resMap['data'] as Map?;
          final bvid =
              _asNonEmptyString(req.queryParameters['bvid']) ??
              _asNonEmptyString(data?['bvid']);
          final session = LazyPlayPrivacyPlugin.findSessionByVideo(bvid: bvid);
          if (session != null && session.isUnplayed) {
            session.needSyncViewOnPlay = true;
            final ownerMid = _asInt((data?['owner'] as Map?)?['mid']);
            if (ownerMid != null) {
              session.ownerMid = ownerMid;
            }
          }
        }
      } else if (req.extra[_retryableKey] == true &&
          Accounts.heartbeat.isLogin) {
        if (response.data case final Map resMap when resMap['code'] != 0) {
          final savedHeaders =
              req.extra[_originalHeadersKey] as Map<String, dynamic>?;
          final cleanHeaders =
              Map<String, dynamic>.from(savedHeaders ?? const {})
                ..remove(HttpHeaders.cookieHeader)
                ..remove('x-bili-mid')
                ..remove('x-bili-aurora-eid')
                ..remove('buvid');
          final cleanExtra = Map<String, dynamic>.from(req.extra)
            ..remove('account')
            ..remove(LazyPlayPrivacyPlugin.anonymizedExtraKey)
            ..remove(_retryableKey)
            ..remove(_originalHeadersKey)
            ..[LazyPlayPrivacyPlugin.bypassExtraKey] = true;
          final retryOptions = req.copyWith(
            headers: cleanHeaders,
            extra: cleanExtra,
          );
          _dio
              .fetch<dynamic>(retryOptions)
              .then(
                handler.resolve,
                onError: (_, _) => handler.next(response),
              );
          return;
        }
      }
    }
    handler.next(response);
  }
}
