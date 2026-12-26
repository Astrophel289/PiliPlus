import 'dart:async';

import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/video/video_type.dart';
import 'package:PiliPlus/models_new/video/video_detail/data.dart';
import 'package:PiliPlus/models_new/video/video_detail/dimension.dart';
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/plugin/lazy_play_privacy/lazy_play_privacy_interceptor.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account_manager/account_mgr.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

class LazyPlayPrivacySession {
  LazyPlayPrivacySession({
    required this.heroTag,
    required this.bvid,
    required this.aid,
    required this.cid,
    this.epId,
    this.seasonId,
    this.isFileSource = false,
    this.isPlaying = false,
  });

  final String heroTag;
  String bvid;
  int aid;
  int cid;
  int? epId;
  int? seasonId;
  bool isFileSource;
  bool isPlaying;
  int? ownerMid;
  bool needSyncViewOnPlay = false;
  bool needSyncMediaListHistoryOnPlay = false;

  bool get isUnplayed =>
      LazyPlayPrivacyPlugin.isEnabled && !isFileSource && !isPlaying;
}

abstract final class LazyPlayPrivacyPlugin {
  static final Object _sessionZoneKey = Object();
  static final Object _bypassZoneKey = Object();

  static const String bypassExtraKey = '_lazyPlayPrivacyBypass';
  static const String anonymizedExtraKey = '_lazyPlayPrivacyAnonymized';

  static final List<LazyPlayPrivacySession> _sessions = [];
  static final Map<String, LazyPlayPrivacySession> _sessionsByTag = {};

  static bool get isEnabled => Pref.lazyPlayPrivacy;

  static bool get shouldUseGlobalAnonymous => isEnabled && !Pref.autoPlayEnable;

  static bool get isBypassedInCurrentZone =>
      Zone.current[_bypassZoneKey] == true;

  static LazyPlayPrivacySession? get scopedSession =>
      Zone.current[_sessionZoneKey] as LazyPlayPrivacySession?;

  /// Inserts [LazyPlayPrivacyInterceptor] immediately before [AccountManager].
  /// Safe to call multiple times (idempotent).
  static void install({Dio? dio}) {
    final targetDio = dio ?? Request.dio;
    if (targetDio.interceptors.any((e) => e is LazyPlayPrivacyInterceptor)) {
      return;
    }
    final interceptor = LazyPlayPrivacyInterceptor(targetDio);
    final idx = targetDio.interceptors.indexWhere((e) => e is AccountManager);
    if (idx >= 0) {
      targetDio.interceptors.insert(idx, interceptor);
    } else {
      targetDio.interceptors.insert(0, interceptor);
    }
  }

  static LazyPlayPrivacySession registerSession(
    VideoDetailController controller,
  ) {
    final existing = _sessionsByTag[controller.heroTag];
    if (existing != null) {
      existing
        ..bvid = controller.bvid
        ..aid = controller.aid
        ..cid = controller.cid.rawValue
        ..epId = controller.epId
        ..seasonId = controller.seasonId
        ..isFileSource = controller.isFileSource
        ..isPlaying = controller.autoPlay;
      _sessions
        ..remove(existing)
        ..add(existing);
      return existing;
    }
    final session = LazyPlayPrivacySession(
      heroTag: controller.heroTag,
      bvid: controller.bvid,
      aid: controller.aid,
      cid: controller.cid.rawValue,
      epId: controller.epId,
      seasonId: controller.seasonId,
      isFileSource: controller.isFileSource,
      isPlaying: controller.autoPlay,
    );
    _sessionsByTag[controller.heroTag] = session;
    _sessions.add(session);
    return session;
  }

  @visibleForTesting
  static LazyPlayPrivacySession registerRawSession({
    required String heroTag,
    required String bvid,
    required int aid,
    required int cid,
    int? epId,
    int? seasonId,
    bool isFileSource = false,
    bool isPlaying = false,
  }) {
    final existing = _sessionsByTag[heroTag];
    if (existing != null) {
      existing
        ..bvid = bvid
        ..aid = aid
        ..cid = cid
        ..epId = epId
        ..seasonId = seasonId
        ..isFileSource = isFileSource
        ..isPlaying = isPlaying;
      _sessions
        ..remove(existing)
        ..add(existing);
      return existing;
    }
    final session = LazyPlayPrivacySession(
      heroTag: heroTag,
      bvid: bvid,
      aid: aid,
      cid: cid,
      epId: epId,
      seasonId: seasonId,
      isFileSource: isFileSource,
      isPlaying: isPlaying,
    );
    _sessionsByTag[heroTag] = session;
    _sessions.add(session);
    return session;
  }

  static void updateSession(VideoDetailController controller) {
    final session = _sessionsByTag[controller.heroTag];
    if (session == null) return;
    session
      ..bvid = controller.bvid
      ..aid = controller.aid
      ..cid = controller.cid.rawValue
      ..epId = controller.epId
      ..seasonId = controller.seasonId
      ..isFileSource = controller.isFileSource
      ..isPlaying = controller.autoPlay;
  }

  static void setPlaying(VideoDetailController controller, bool playing) {
    final session = _sessionsByTag[controller.heroTag];
    if (session != null) {
      session.isPlaying = playing;
    }
  }

  @visibleForTesting
  static void setRawSessionPlaying(String heroTag, bool playing) {
    final session = _sessionsByTag[heroTag];
    if (session != null) {
      session.isPlaying = playing;
    }
  }

  static void resetSession(
    VideoDetailController controller, {
    bool preserveNeedSyncView = false,
  }) {
    final session = _sessionsByTag[controller.heroTag];
    if (session == null) return;
    session
      ..needSyncMediaListHistoryOnPlay = false
      ..ownerMid = null;
    if (!preserveNeedSyncView) {
      session.needSyncViewOnPlay = false;
    }
  }

  static void unregisterSession(String heroTag) {
    final session = _sessionsByTag.remove(heroTag);
    if (session != null) {
      _sessions.remove(session);
    }
  }

  @visibleForTesting
  static void resetAllForTest() {
    _sessions.clear();
    _sessionsByTag.clear();
  }

  static LazyPlayPrivacySession? getSession(String heroTag) =>
      _sessionsByTag[heroTag];

  static LazyPlayPrivacySession? findSessionByVideo({
    String? bvid,
    int? aid,
    int? cid,
  }) {
    for (var i = _sessions.length - 1; i >= 0; i--) {
      final session = _sessions[i];
      if (bvid != null && bvid.isNotEmpty && session.bvid == bvid) {
        return session;
      }
      if (aid != null && session.aid == aid) {
        return session;
      }
      if (cid != null && session.cid == cid) {
        return session;
      }
    }
    return null;
  }

  static LazyPlayPrivacySession? findSessionByPgc({
    int? epId,
    int? seasonId,
  }) {
    for (var i = _sessions.length - 1; i >= 0; i--) {
      final session = _sessions[i];
      if (epId != null && session.epId == epId) {
        return session;
      }
      if (seasonId != null && session.seasonId == seasonId) {
        return session;
      }
    }
    return null;
  }

  static LazyPlayPrivacySession? findUnplayedSessionByOwnerMid(int mid) {
    for (var i = _sessions.length - 1; i >= 0; i--) {
      final session = _sessions[i];
      if (session.ownerMid == mid) {
        return session;
      }
    }
    return null;
  }

  static R runWithSession<R>(
    VideoDetailController controller,
    R Function() body,
  ) {
    final session = _sessionsByTag[controller.heroTag];
    if (session != null) {
      return runZoned(body, zoneValues: {_sessionZoneKey: session});
    }
    return body();
  }

  @visibleForTesting
  static R runWithRawSession<R>(
    LazyPlayPrivacySession session,
    R Function() body,
  ) => runZoned(body, zoneValues: {_sessionZoneKey: session});

  static R runBypass<R>(R Function() body) =>
      runZoned(body, zoneValues: {_bypassZoneKey: true});

  static bool shouldDeferStreamInit(VideoDetailController controller) =>
      isEnabled && !controller.isFileSource && !controller.autoPlay;

  static bool shouldQueryVideoUrlOnInit(VideoDetailController controller) =>
      !shouldDeferStreamInit(controller);

  static bool shouldPreInitPlayer(VideoDetailController controller) {
    if (isEnabled) {
      return controller.isFileSource &&
          controller.plPlayerController.preInitPlayer &&
          !controller.plPlayerController.processing;
    }
    return (controller.plPlayerController.preInitPlayer &&
            !controller.plPlayerController.processing) &&
        (controller.isFileSource ||
            controller.videoPlayerKey.currentState?.mounted == true);
  }

  static bool shouldPreInitPlayerOnResume(VideoDetailController controller) {
    if (isEnabled) {
      return controller.isFileSource &&
          controller.plPlayerController.preInitPlayer;
    }
    return controller.plPlayerController.preInitPlayer &&
        !controller.isQuerying &&
        controller.videoUrl != null;
  }

  static void markNeedSyncMediaListHistory(VideoDetailController controller) {
    _sessionsByTag[controller.heroTag]?.needSyncMediaListHistoryOnPlay = true;
  }

  static bool takeNeedSyncViewOnPlay(VideoDetailController controller) {
    return _sessionsByTag[controller.heroTag]?.needSyncViewOnPlay ?? false;
  }

  static void restoreNeedSyncViewOnPlay(
    VideoDetailController controller,
    bool value,
  ) {
    final session = _sessionsByTag[controller.heroTag];
    if (session != null) {
      session.needSyncViewOnPlay = value;
    }
  }

  static void onPlayStarted(VideoDetailController controller) {
    final session = _sessionsByTag[controller.heroTag];
    if (session == null) return;
    session.isPlaying = true;
    if (controller.isFileSource) return;
    if (session.needSyncViewOnPlay) {
      session.needSyncViewOnPlay = false;
      if (controller.isUgc && Accounts.heartbeat.isLogin) {
        unawaited(runBypass(() => VideoHttp.videoIntro(bvid: controller.bvid)));
      }
    }
    if (session.needSyncMediaListHistoryOnPlay) {
      session.needSyncMediaListHistoryOnPlay = false;
      controller.updateMediaListHistory(controller.aid);
    }
  }

  @visibleForTesting
  static Future<void> syncViewOnPlayForTest(
    LazyPlayPrivacySession session,
  ) async {
    session.isPlaying = true;
    if (session.needSyncViewOnPlay && Accounts.heartbeat.isLogin) {
      session.needSyncViewOnPlay = false;
      await runBypass(() => VideoHttp.videoIntro(bvid: session.bvid));
    }
  }

  static int? resolveTimeLength(VideoDetailController controller) {
    if (controller.data.timeLength case final len?) return len;
    if (!controller.isFileSource) {
      try {
        if (controller.isUgc) {
          final detail = controller.ugcIntroCtr.videoDetail.rawValue;
          final partDuration = detail.pages
              ?.firstWhereOrNull((e) => e.cid == controller.cid.rawValue)
              ?.duration;
          final sec = partDuration ?? detail.duration;
          if (sec != null && sec > 0) return sec * 1000;
        } else {
          final duration = controller.pgcIntroCtr
              .findEpisode(controller.cid.rawValue)
              .duration;
          if (duration != null && duration > 0) {
            return controller.videoType == VideoType.pugv
                ? duration * 1000
                : duration;
          }
        }
      } catch (_) {}
    }
    return null;
  }

  static void syncUgcDimensionIfDeferred(
    VideoDetailController controller,
    VideoDetailData detail,
    int cid,
  ) {
    if (!shouldDeferStreamInit(controller)) return;
    final partDimension = detail.pages
        ?.firstWhereOrNull((e) => e.cid == cid)
        ?.dimension;
    controller.updateVideoDimension(partDimension ?? detail.dimension);
  }

  static void syncDimensionIfDeferred(
    VideoDetailController controller,
    Dimension? dimension,
  ) {
    if (!shouldDeferStreamInit(controller)) return;
    controller.updateVideoDimension(dimension);
  }
}
