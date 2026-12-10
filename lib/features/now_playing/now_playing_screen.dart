import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../core/models/media_models.dart';
import '../../core/providers/sonic_providers.dart';
import '../../core/services/lyrics_service.dart';
import '../../core/services/offline_download_service.dart';
import '../../core/services/sonic_audio_engine.dart';
import '../../core/theme/sonic_tokens.dart';
import '../../core/utils/app_locale.dart';
import '../../shared/widgets/common_badges.dart';
import '../browser/web_browser_screen.dart';
import '../library/channel_detail_screen.dart';
import '../overlays/equalizer_modal.dart';
import '../overlays/playlist_modals.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

final _kWebWatchBase = String.fromCharCodes([
  104, 116, 116, 112, 115, 58, 47, 47, 109, 46, 121, 111, 117, 116, 117,
  98, 101, 46, 99, 111, 109, 47, 119, 97, 116, 99, 104, 63, 118, 61
]);

class NowPlayingScreen extends ConsumerStatefulWidget {
  const NowPlayingScreen({super.key});

  static Future<void> open(BuildContext context) {
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      final shortestSide = MediaQuery.sizeOf(context).shortestSide;
      final isDesktopOrTablet =
          shortestSide >= 600 && MediaQuery.sizeOf(context).width >= 700;
      if (!isDesktopOrTablet) {
        container.read(mobileFullPlayerOpenProvider.notifier).state = true;
        return Future.value();
      }
    } catch (_) {}
    return Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const NowPlayingScreen(),
      ),
    );
  }

  @override
  ConsumerState<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends ConsumerState<NowPlayingScreen> {
  int _rightQueueTab = 0; // 0: PLAYLIST, 1: HABIT AI
  bool _isFullscreenOpen = false;
  bool _showFullscreenControls = true;
  Timer? _fullscreenHudTimer;
  final GlobalKey _stageKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    SonicAudioEngine.instance.onStopDismiss = () {
      WebVideoManager.instance.release();
    };
  }

  void _onUserInteraction() {
    _fullscreenHudTimer?.cancel();
    if (!_showFullscreenControls) {
      setState(() => _showFullscreenControls = true);
    }
    _fullscreenHudTimer = Timer(const Duration(milliseconds: 4000), () {
      if (mounted) setState(() => _showFullscreenControls = false);
    });
  }

  void _toggleFullscreenControls() {
    _fullscreenHudTimer?.cancel();
    if (!_showFullscreenControls) {
      setState(() => _showFullscreenControls = true);
      _fullscreenHudTimer = Timer(const Duration(milliseconds: 4000), () {
        if (mounted) setState(() => _showFullscreenControls = false);
      });
    } else {
      setState(() => _showFullscreenControls = false);
    }
  }

  void _setFullscreen(bool open) {
    _fullscreenHudTimer?.cancel();
    setState(() {
      _isFullscreenOpen = open;
      if (open) {
        _showFullscreenControls = true;
      }
    });
    if (open) {
      _onUserInteraction();
    }
    // Temporarily ignore resize pauses in WebView for 1.2s during layout transition
    WebVideoManager.instance.controller?.runJavaScript(
      "try { window._slIgnorePauseTemporarily = true; setTimeout(function() { window._slIgnorePauseTemporarily = false; }, 1200); } catch(e){}"
    );
  }

  void _minimize() {
    try {
      WebVideoManager.instance.controller?.runJavaScript(
        "try { window._slIgnorePauseTemporarily = true; setTimeout(function() { window._slIgnorePauseTemporarily = false; }, 1200); } catch(e){}"
      );
      ref.read(mobileFullPlayerOpenProvider.notifier).state = false;
    } catch (_) {}
    try {
      ref.read(cockpitSplitDetailOpenProvider.notifier).state = false;
    } catch (_) {}
    final shortestSide = MediaQuery.sizeOf(context).shortestSide;
    final isDesktopOrTablet =
        shortestSide >= 600 && MediaQuery.sizeOf(context).width >= 700;
    if (isDesktopOrTablet && Navigator.of(context).canPop()) {
      Navigator.of(context).maybePop();
    }
  }

  @override
  void dispose() {
    _fullscreenHudTimer?.cancel();
    super.dispose();
  }

  Future<void> _onToggleVideoMode(bool wantVideo, PlaybackSnapshot snap) async {
    if (wantVideo == snap.isVideoMode) return;
    if (wantVideo) {
      final settings = ref.read(settingsProvider);
      final motion = ref.read(vehicleMotionProvider).valueOrNull;
      if (settings.drivingVideoLockout &&
          motion != null &&
          motion.isMovingOverThreshold) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: SonicTokens.warningAmber,
            content: Text(
              'Driving Lockout Active: Video disabled above 5 km/h for your safety.',
              style: TextStyle(color: Colors.black, fontWeight: FontWeight.w700),
            ),
          ),
        );
        return;
      }
    }
    await SonicAudioEngine.instance.setVideoMode(wantVideo);
    if (!wantVideo) {
      await SonicAudioEngine.instance.play();
    }
  }

  @override
  Widget build(BuildContext context) {
    final snap = ref.watch(playbackSnapshotProvider).valueOrNull ??
        SonicAudioEngine.instance.snapshot;
    final settings = ref.watch(settingsProvider);
    final track = snap.currentTrack;
    final isMobilePhone = MediaQuery.sizeOf(context).shortestSide < 600;

    // Fullscreen video is strictly manual: only active when user explicitly taps fullscreen!
    final showFullscreenVideo =
        snap.isVideoMode && track != null && _isFullscreenOpen;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): () =>
            SonicAudioEngine.instance.togglePlayPause(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            SonicAudioEngine.instance.seekRelative(const Duration(seconds: -10)),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            SonicAudioEngine.instance.seekRelative(const Duration(seconds: 10)),
        const SingleActivator(LogicalKeyboardKey.keyF): () {
          final vc = SonicAudioEngine.instance.videoController;
          if (snap.isVideoMode && vc != null) {
            _FullscreenVideoPage.open(context, vc);
          }
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (showFullscreenVideo) {
            setState(() {
              _isFullscreenOpen = false;
            });
            return;
          }
          _minimize();
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor:
              showFullscreenVideo ? Colors.black : SonicTokens.surfaceBase,
          body: Stack(
            fit: StackFit.expand,
            children: [
              SafeArea(
                top: !showFullscreenVideo,
                bottom: !showFullscreenVideo,
                left: !showFullscreenVideo,
                right: !showFullscreenVideo,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final isWide = !isMobilePhone && constraints.maxWidth >= 900;
                    if (isWide) {
                      return _buildWidescreenCockpit(
                        context,
                        snap,
                        settings,
                        track,
                        isFullscreen: showFullscreenVideo,
                        stageKey: _stageKey,
                      );
                    }
                    return _buildMobilePlayer(
                      context,
                      snap,
                      settings,
                      track,
                      isFullscreen: showFullscreenVideo,
                      stageKey: _stageKey,
                    );
                  },
                ),
              ),
              if (showFullscreenVideo)
                _buildFullscreenVideoControls(
                  context,
                  snap,
                  track,
                  onExit: () => _setFullscreen(false),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFullscreenVideoControls(
    BuildContext context,
    PlaybackSnapshot snap,
    MediaTrack? track, {
    VoidCallback? onExit,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggleFullscreenControls,
      child: AnimatedOpacity(
        opacity: _showFullscreenControls ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 250),
        child: IgnorePointer(
          ignoring: !_showFullscreenControls,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Top Bar
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withOpacity(0.75),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: SafeArea(
                    bottom: false,
                    child: Row(
                      children: [
                        InkWell(
                          onTap: onExit ?? () => _setFullscreen(false),
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.65),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white24),
                            ),
                            child: const Icon(
                              Icons.fullscreen_exit_rounded,
                              color: Colors.white,
                              size: 24,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () {
                            _onUserInteraction();
                            final vid = WebVideoManager.instance.activeVideoId;
                            if (vid != null) {
                              WebVideoManager.instance.recoverFromStreamError(
                                snap.position.inSeconds.toDouble(),
                                force: true,
                              );
                            }
                          },
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.65),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white24),
                            ),
                            child: const Icon(
                              Icons.refresh_rounded,
                              color: Colors.white,
                              size: 24,
                            ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                track?.title ?? 'Soniclane Video',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (track?.artist != null &&
                                  track!.artist.isNotEmpty)
                                Text(
                                  track.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white.withOpacity(0.75),
                                    fontSize: 12,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        _AudioVideoTogglePill(
                          isVideo: snap.isVideoMode,
                          onChanged: (wantVideo) =>
                              _onToggleVideoMode(wantVideo, snap),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // Bottom Bar: Scrubber + Controls (Tua 10s, Previous, Play/Pause, Next, Tua 10s)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [
                        Colors.black.withOpacity(0.85),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _CockpitScrubber(
                          position: snap.position,
                          duration: snap.duration,
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            // 10s Replay
                            CockpitTouchButton(
                              onTap: () {
                                _onUserInteraction();
                                SonicAudioEngine.instance.seekRelative(
                                    const Duration(seconds: -10));
                              },
                              backgroundColor: Colors.black.withOpacity(0.5),
                              borderRadius: BorderRadius.circular(999),
                              minSize: 42,
                              child: const Icon(Icons.replay_10_rounded,
                                  size: 24, color: Colors.white),
                            ),
                            const SizedBox(width: 20),
                            // Previous Track
                            CockpitTouchButton(
                              onTap: () {
                                _onUserInteraction();
                                SonicAudioEngine.instance.skipToPrevious();
                              },
                              backgroundColor: Colors.black.withOpacity(0.5),
                              borderRadius: BorderRadius.circular(999),
                              minSize: 46,
                              child: const Icon(Icons.skip_previous_rounded,
                                  size: 30, color: Colors.white),
                            ),
                            const SizedBox(width: 20),
                            // Play / Pause
                            InkWell(
                              onTap: () {
                                _onUserInteraction();
                                SonicAudioEngine.instance.togglePlayPause();
                              },
                              borderRadius: BorderRadius.circular(999),
                              child: Container(
                                width: 54,
                                height: 54,
                                decoration: const BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: LinearGradient(
                                    colors: [
                                      SonicTokens.primaryContainer,
                                      SonicTokens.primaryRed
                                    ],
                                  ),
                                ),
                                child: Icon(
                                  snap.isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  size: 32,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(width: 20),
                            // Next Track
                            CockpitTouchButton(
                              onTap: () {
                                _onUserInteraction();
                                SonicAudioEngine.instance.skipToNext();
                              },
                              backgroundColor: Colors.black.withOpacity(0.5),
                              borderRadius: BorderRadius.circular(999),
                              minSize: 46,
                              child: const Icon(Icons.skip_next_rounded,
                                  size: 30, color: Colors.white),
                            ),
                            const SizedBox(width: 20),
                            // Forward 10s
                            CockpitTouchButton(
                              onTap: () {
                                _onUserInteraction();
                                SonicAudioEngine.instance.seekRelative(
                                    const Duration(seconds: 10));
                              },
                              backgroundColor: Colors.black.withOpacity(0.5),
                              borderRadius: BorderRadius.circular(999),
                              minSize: 42,
                              child: const Icon(Icons.forward_10_rounded,
                                  size: 24, color: Colors.white),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobilePlayer(
    BuildContext context,
    PlaybackSnapshot snap,
    AppSettings settings,
    MediaTrack? track, {
    bool isFullscreen = false,
    Key? stageKey,
  }) {
    return Column(
      children: [
        // Top Header: Thu nhỏ | [ Audio | Video ] | User
        if (!isFullscreen)
          Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                CockpitTouchButton(
                  onTap: _minimize,
                  backgroundColor: SonicTokens.surfaceCard,
                  borderRadius: BorderRadius.circular(999),
                  child: const Icon(Icons.keyboard_arrow_down_rounded,
                      size: 30),
                ),
                _AudioVideoTogglePill(
                  isVideo: snap.isVideoMode,
                  onChanged: (v) => _onToggleVideoMode(v, snap),
                ),
                InkWell(
                  onTap: () {
                    ref.read(activeTabProvider.notifier).state = 2;
                    Navigator.of(context).pop();
                  },
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: SonicTokens.primaryContainer,
                    ),
                    child: const Icon(Icons.person_rounded,
                        color: SonicTokens.onPrimaryContainer, size: 22),
                  ),
                ),
              ],
            ),
          ),
        // Stage Box (Video or Artwork) - ALWAYS in this exact Expanded slot!
        Expanded(
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: isFullscreen ? 0 : 16,
              vertical: isFullscreen ? 0 : 4,
            ),
            child: Center(
              child: AspectRatio(
                aspectRatio: isFullscreen
                    ? MediaQuery.sizeOf(context).aspectRatio
                    : 16 / 9,
                child: _MediaStageBox(
                  key: stageKey,
                  track: track,
                  isVideoMode: snap.isVideoMode,
                  isPlaying: snap.isPlaying,
                  position: snap.position,
                  aspectRatio: isFullscreen
                    ? MediaQuery.sizeOf(context).aspectRatio
                    : 16 / 9,
                  cleanMobileStage: true,
                  isFullscreen: isFullscreen,
                  onToggleFullscreen: () => _setFullscreen(!isFullscreen),
                ),
              ),
            ),
          ),
        ),
        // Bottom Controls (Title, Scrubber, Transport) - hidden when isFullscreen
        if (!isFullscreen)
          SingleChildScrollView(
            physics: const ClampingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _CleanMobileTitleBlock(track: track),
                const SizedBox(height: 8),
                if (track != null)
                  _MobileActionStrip(track: track, snap: snap),
                if (track != null) _ActivePlaylistRow(snap: snap),
                const SizedBox(height: 10),
                _CockpitScrubber(
                  position: snap.position,
                  duration: snap.duration,
                ),
                const SizedBox(height: 12),
                _TransportCluster(
                  snap: snap,
                  centerPlaySize: SonicTokens.mobilePlaySize,
                  includeShuffleRepeat: false,
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildWidescreenCockpit(
    BuildContext context,
    PlaybackSnapshot snap,
    AppSettings settings,
    MediaTrack? track, {
    bool isFullscreen = false,
    Key? stageKey,
  }) {
    return Column(
      children: [
        // Top HUD Meta Bar
        if (!isFullscreen)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            child: Row(
              children: [
                CockpitTouchButton(
                  onTap: _minimize,
                  backgroundColor: SonicTokens.surfaceContainer,
                  child: const Icon(Icons.keyboard_arrow_down_rounded, size: 28),
                ),
                const SizedBox(width: 14),
                _AudioVideoTogglePill(
                  isVideo: snap.isVideoMode,
                  onChanged: (v) => _onToggleVideoMode(v, snap),
                ),
                if (snap.isVideoMode) ...[
                  const SizedBox(width: 14),
                  CockpitTouchButton(
                    onTap: () => _setFullscreen(true),
                    backgroundColor: SonicTokens.surfaceElevated,
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.fullscreen_rounded,
                            size: 20, color: SonicTokens.secondaryContainer),
                        SizedBox(width: 6),
                        Text(
                          'Theater Fullscreen',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: SonicTokens.surfaceContainer,
                    borderRadius: BorderRadius.circular(SonicTokens.radiusLg),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.circle,
                          size: 9, color: SonicTokens.secondaryContainer),
                      const SizedBox(width: 8),
                      Text(
                        track?.qualityBadge ?? '96kHz / 24-bit FLAC',
                        style: const TextStyle(
                          color: SonicTokens.secondaryLight,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              isFullscreen ? 0 : 20,
              isFullscreen ? 0 : 8,
              isFullscreen ? 0 : 20,
              isFullscreen ? 0 : 20,
            ),
            child: isFullscreen
                ? Center(
                    child: AspectRatio(
                      aspectRatio: MediaQuery.sizeOf(context).aspectRatio,
                      child: _MediaStageBox(
                        key: stageKey,
                        track: track,
                        isVideoMode: snap.isVideoMode,
                        isPlaying: snap.isPlaying,
                        position: snap.position,
                        aspectRatio: MediaQuery.sizeOf(context).aspectRatio,
                        cleanMobileStage: false,
                        isFullscreen: true,
                        onToggleFullscreen: () {
                          setState(() {
                            _isFullscreenOpen = false;
                          });
                        },
                      ),
                    ),
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // LEFT COLUMN (~58%): Media Stage + Transport
                      Expanded(
                        flex: 58,
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _MediaStageBox(
                                key: stageKey,
                                track: track,
                                isVideoMode: snap.isVideoMode,
                                isPlaying: snap.isPlaying,
                                position: snap.position,
                                aspectRatio: 16 / 9,
                                cleanMobileStage: false,
                                onToggleFullscreen: () => _setFullscreen(true),
                              ),
                              const SizedBox(height: 16),
                              _TrackTitleRow(
                                track: track,
                                isLiked: snap.isLiked,
                                onLike: () => SonicAudioEngine.instance
                                    .toggleLikeCurrent(),
                                onAddPlaylist: track != null
                                    ? () => AddToPlaylistSheet.show(
                                        context, track)
                                    : null,
                              ),
                              const SizedBox(height: 14),
                              _CockpitScrubber(
                                position: snap.position,
                                duration: snap.duration,
                              ),
                              const SizedBox(height: 14),
                              _TransportCluster(
                                snap: snap,
                                centerPlaySize: SonicTokens.primaryPlaySize,
                              ),
                              const SizedBox(height: 16),
                              _AudioUtilityStrip(snap: snap),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 24),
                      // RIGHT COLUMN (~42%): Up Next Queue & Habit AI
                      Expanded(
                        flex: 42,
                        child: _QueueSidePanel(
                          snap: snap,
                          settings: settings,
                          activeTab: _rightQueueTab,
                          onTabChanged: (t) =>
                              setState(() => _rightQueueTab = t),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

class _AudioVideoTogglePill extends StatelessWidget {
  final bool isVideo;
  final ValueChanged<bool> onChanged;

  const _AudioVideoTogglePill({
    required this.isVideo,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: SonicTokens.surfaceLowest,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SonicTokens.glassBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ModeChip(
            label: 'AUDIO',
            icon: Icons.audiotrack_rounded,
            active: !isVideo,
            activeColor: SonicTokens.secondaryContainer,
            onTap: () => onChanged(false),
          ),
          _ModeChip(
            label: 'VIDEO',
            icon: Icons.videocam_rounded,
            active: isVideo,
            activeColor: SonicTokens.primaryRed,
            onTap: () => onChanged(true),
          ),
        ],
      ),
    );
  }
}

/// 50% split detail player pane for widescreen cockpit displays (tablets, car dashboards, desktop).
/// Opens alongside the playlist or search results, with an option to expand to full screen.
class CockpitDetailPane extends ConsumerWidget {
  final PlaybackSnapshot snap;
  final bool isFullscreen;
  final VoidCallback onClose;
  final VoidCallback onOpenFullscreen;
  final VoidCallback? onToggleFullscreen;

  const CockpitDetailPane({
    super.key,
    required this.snap,
    this.isFullscreen = false,
    required this.onClose,
    required this.onOpenFullscreen,
    this.onToggleFullscreen,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = snap.currentTrack;
    final isVideo = snap.isVideoMode;
    final showFull = isFullscreen && isVideo;

    return Container(
      decoration: BoxDecoration(
        color: showFull ? Colors.black : SonicTokens.surfaceBase,
        border: showFull
            ? null
            : const Border(
                right: BorderSide(color: SonicTokens.divider, width: 1)),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Column(
            children: [
              // Top Bar: [ ĐANG PHÁT ]  [ AUDIO | VIDEO ]  [ Phóng to ]  [ Thu nhỏ X ]
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                height: showFull ? 0 : 42,
                child: showFull
                    ? const SizedBox.shrink()
                    : Container(
                        height: 42,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: SonicTokens.surfaceLowest.withOpacity(0.92),
                          border: const Border(
                            bottom:
                                BorderSide(color: SonicTokens.divider, width: 1),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.play_circle_fill_rounded,
                              size: 16,
                              color: SonicTokens.secondaryContainer,
                            ),
                            const SizedBox(width: 6),
                            const Text(
                              'ĐANG PHÁT',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.8,
                                color: SonicTokens.secondaryLight,
                              ),
                            ),
                            const Spacer(),
                            _AudioVideoTogglePill(
                              isVideo: snap.isVideoMode,
                              onChanged: (wantVideo) async {
                                if (wantVideo) {
                                  final settings = ref.read(settingsProvider);
                                  final motion =
                                      ref.read(vehicleMotionProvider).valueOrNull;
                                  if (settings.drivingVideoLockout &&
                                      motion != null &&
                                      motion.isMovingOverThreshold) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        backgroundColor: SonicTokens.warningAmber,
                                        content: Text(
                                          'Driving Lockout: Video disabled while vehicle is moving.',
                                          style: TextStyle(
                                              color: Colors.black,
                                              fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                    );
                                    return;
                                  }
                                }
                                await SonicAudioEngine.instance
                                    .setVideoMode(wantVideo);
                                if (!wantVideo) {
                                  await SonicAudioEngine.instance.play();
                                }
                              },
                            ),
                            const SizedBox(width: 4),
                            IconButton(
                              tooltip: 'Phóng to toàn màn hình',
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                  minWidth: 32, minHeight: 32),
                              icon: const Icon(
                                Icons.fullscreen_rounded,
                                size: 22,
                                color: SonicTokens.secondaryContainer,
                              ),
                              onPressed: onToggleFullscreen ?? onOpenFullscreen,
                            ),
                            IconButton(
                              tooltip: 'Thu nhỏ',
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                  minWidth: 32, minHeight: 32),
                              icon: const Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: SonicTokens.textSecondary,
                              ),
                              onPressed: onClose,
                            ),
                          ],
                        ),
                      ),
              ),
              // Stage Box - ALWAYS in this exact Expanded slot!
              Expanded(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    showFull ? 0 : 14,
                    showFull ? 0 : 8,
                    showFull ? 0 : 14,
                    showFull ? 0 : 4,
                  ),
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: showFull
                          ? MediaQuery.sizeOf(context).aspectRatio
                          : 16 / 9,
                      child: _MediaStageBox(
                        key: const ValueKey('cockpit_detail_stage'),
                        track: track,
                        isVideoMode: snap.isVideoMode,
                        isPlaying: snap.isPlaying,
                        position: snap.position,
                        aspectRatio: showFull
                            ? MediaQuery.sizeOf(context).aspectRatio
                            : 16 / 9,
                        cleanMobileStage: true,
                        isFullscreen: showFull,
                        onToggleFullscreen:
                            onToggleFullscreen ?? onOpenFullscreen,
                      ),
                    ),
                  ),
                ),
              ),
              // Bottom Controls: Title, Scrubber, Transport - hidden when showFull
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                height: showFull ? 0 : null,
                child: showFull
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        track?.title ?? 'No Track Playing',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        track?.artist ?? 'Soniclane Cabin',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          color: SonicTokens.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (track != null) ...[
                                  IconButton(
                                    icon: Icon(
                                      snap.isLiked
                                          ? Icons.favorite_rounded
                                          : Icons.favorite_border_rounded,
                                      color: snap.isLiked
                                          ? SonicTokens.primaryRed
                                          : SonicTokens.textSecondary,
                                      size: 19,
                                    ),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                        minWidth: 32, minHeight: 32),
                                    onPressed: () => SonicAudioEngine
                                        .instance
                                        .toggleLikeCurrent(),
                                  ),
                                  const SizedBox(width: 4),
                                  IconButton(
                                    icon: const Icon(Icons.playlist_add_rounded,
                                        size: 21,
                                        color:
                                            SonicTokens.secondaryContainer),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                        minWidth: 32, minHeight: 32),
                                    onPressed: () => AddToPlaylistSheet.show(
                                        context, track),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 4),
                            _CockpitScrubber(
                              position: snap.position,
                              duration: snap.duration,
                            ),
                            const SizedBox(height: 6),
                            _TransportCluster(
                              snap: snap,
                              centerPlaySize: 48,
                              buttonMinSize: 36,
                            ),
                          ],
                        ),
                      ),
              ),
            ],
          ),
          if (showFull)
            Positioned(
              top: 14,
              left: 14,
              child: SafeArea(
                child: InkWell(
                  onTap: onToggleFullscreen ?? onOpenFullscreen,
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.65),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white24),
                    ),
                    child: const Icon(Icons.fullscreen_exit_rounded,
                        color: Colors.white, size: 24),
                  ),
                ),
              ),
            ),
          if (showFull)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withOpacity(0.85),
                      Colors.transparent,
                    ],
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _CockpitScrubber(
                        position: snap.position,
                        duration: snap.duration,
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          CockpitTouchButton(
                            onTap: () => SonicAudioEngine.instance
                                .seekRelative(const Duration(seconds: -10)),
                            backgroundColor: Colors.black.withOpacity(0.5),
                            borderRadius: BorderRadius.circular(999),
                            minSize: 42,
                            child: const Icon(Icons.replay_10_rounded,
                                size: 24, color: Colors.white),
                          ),
                          const SizedBox(width: 20),
                          CockpitTouchButton(
                            onTap: () =>
                                SonicAudioEngine.instance.skipToPrevious(),
                            backgroundColor: Colors.black.withOpacity(0.5),
                            borderRadius: BorderRadius.circular(999),
                            minSize: 46,
                            child: const Icon(Icons.skip_previous_rounded,
                                size: 30, color: Colors.white),
                          ),
                          const SizedBox(width: 20),
                          InkWell(
                            onTap: () =>
                                SonicAudioEngine.instance.togglePlayPause(),
                            borderRadius: BorderRadius.circular(999),
                            child: Container(
                              width: 54,
                              height: 54,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: LinearGradient(
                                  colors: [
                                    SonicTokens.primaryContainer,
                                    SonicTokens.primaryRed
                                  ],
                                ),
                              ),
                              child: Icon(
                                snap.isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 32,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          const SizedBox(width: 20),
                          CockpitTouchButton(
                            onTap: () =>
                                SonicAudioEngine.instance.skipToNext(),
                            backgroundColor: Colors.black.withOpacity(0.5),
                            borderRadius: BorderRadius.circular(999),
                            minSize: 46,
                            child: const Icon(Icons.skip_next_rounded,
                                size: 30, color: Colors.white),
                          ),
                          const SizedBox(width: 20),
                          CockpitTouchButton(
                            onTap: () => SonicAudioEngine.instance
                                .seekRelative(const Duration(seconds: 10)),
                            backgroundColor: Colors.black.withOpacity(0.5),
                            borderRadius: BorderRadius.circular(999),
                            minSize: 42,
                            child: const Icon(Icons.forward_10_rounded,
                                size: 24, color: Colors.white),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool active;
  final Color activeColor;
  final VoidCallback onTap;

  const _ModeChip({
    required this.label,
    required this.icon,
    required this.active,
    required this.activeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: active ? activeColor : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          boxShadow: active
              ? [BoxShadow(color: activeColor.withOpacity(0.35), blurRadius: 14)]
              : null,
        ),
        child: Row(
          children: [
            Icon(icon,
                size: 13,
                color: active
                    ? SonicTokens.surfaceBase
                    : SonicTokens.textSecondary),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: active
                    ? SonicTokens.surfaceBase
                    : SonicTokens.textSecondary,
                fontWeight: FontWeight.w800,
                fontSize: 10.5,
                letterSpacing: 0.6,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MediaStageBox extends StatefulWidget {
  final MediaTrack? track;
  final bool isVideoMode;
  final bool isPlaying;
  final Duration position;
  final double aspectRatio;
  final bool cleanMobileStage;
  final bool isFullscreen;
  final VoidCallback? onToggleFullscreen;

  const _MediaStageBox({
    super.key,
    required this.track,
    required this.isVideoMode,
    required this.isPlaying,
    required this.position,
    required this.aspectRatio,
    this.cleanMobileStage = true,
    this.isFullscreen = false,
    this.onToggleFullscreen,
  });

  @override
  State<_MediaStageBox> createState() => _MediaStageBoxState();
}

class _MediaStageBoxState extends State<_MediaStageBox> {
  bool get _isMobileDevice =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    final vc = SonicAudioEngine.instance.videoController;
    final artUrl = track?.thumbnailUrl ?? '';
    final isCustomStream =
        track != null && track.source == TrackSource.customStream;
    final hasPlayableNativeVideo = track != null &&
        ((track.videoStreamUrl != null && track.videoStreamUrl!.isNotEmpty) ||
            track.source == TrackSource.usb ||
            track.source == TrackSource.local ||
            track.source == TrackSource.googleDrive);

    // On mobile devices & tablets, when in Video mode for online custom streams,
    // ALWAYS render the instant Cốc Cốc-style Web Player with ad suppression!
    // For local USB / Dashcam files, native mpv/media_kit is used.
    final renderWebPlayer = widget.isVideoMode &&
        _isMobileDevice &&
        isCustomStream;

    final canRenderNativeVideo = widget.isVideoMode &&
        !renderWebPlayer &&
        vc != null &&
        hasPlayableNativeVideo;

    final stageContent = Stack(
      fit: StackFit.expand,
      children: [
        if (renderWebPlayer) ...[
          _EmbeddedWebVideoStage(
            key: const ValueKey('embedded_web_stage_singleton'),
            videoId: track.id,
            isPlaying: widget.isPlaying,
            isFullscreen: widget.isFullscreen,
            onToggleFullscreen: widget.onToggleFullscreen,
            onOpenBrowser: () => WebBrowserScreen.open(
              context,
              initialUrl: '$_kWebWatchBase${track.id}',
            ),
          ),
        ] else if (canRenderNativeVideo) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(
                widget.isFullscreen ? 0 : SonicTokens.radiusXl),
            child: ColoredBox(
              color: Colors.black,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    onDoubleTap: () => widget.onToggleFullscreen != null
                        ? widget.onToggleFullscreen!()
                        : _FullscreenVideoPage.open(context, vc),
                    child: Video(
                      controller: vc,
                      controls: NoVideoControls,
                      pauseUponEnteringBackgroundMode: false,
                      wakelock: false,
                    ),
                  ),
                  ValueListenableBuilder<Rect?>(
                    valueListenable: vc.rect,
                    builder: (context, rect, _) {
                      final ready =
                          rect != null && rect.width > 1 && rect.height > 1;
                      if (ready) return const SizedBox.shrink();
                      return Container(
                        color: Colors.black,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: const Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 26,
                              height: 26,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: SonicTokens.secondaryContainer,
                              ),
                            ),
                            SizedBox(height: 10),
                            Text(
                              'Loading video stream...',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          if (!widget.isFullscreen)
            Positioned(
              bottom: 10,
              right: 10,
              child: InkWell(
                onTap: () => widget.onToggleFullscreen != null
                    ? widget.onToggleFullscreen!()
                    : _FullscreenVideoPage.open(context, vc),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.65),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white24),
                  ),
                  child: const Icon(
                    Icons.fullscreen_rounded,
                    color: Colors.white,
                    size: 26,
                  ),
                ),
              ),
            ),
        ] else ...[
          TrackArtwork(
            url: artUrl,
            radius: SonicTokens.radiusXl,
            fallbackIcon: Icons.album_rounded,
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(SonicTokens.radiusXl),
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withOpacity(0.28),
                    Colors.black.withOpacity(0.62),
                  ],
                ),
              ),
              child: track != null
                  ? _AudioWaveformAndLyricsOverlay(
                      track: track,
                      isPlaying: widget.isPlaying,
                      position: widget.position,
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ],
        if (!widget.cleanMobileStage && track != null) ...[
          if (!widget.isVideoMode)
            Positioned(
              top: 12,
              left: 12,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: SonicTokens.surfaceLowest.withOpacity(0.82),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.circle,
                        size: 8, color: SonicTokens.secondaryContainer),
                    const SizedBox(width: 6),
                    Text(
                      track.source == TrackSource.usb
                          ? 'LOSSLESS USB HI-RES'
                          : 'CABIN AUDIO',
                      style: const TextStyle(
                        color: SonicTokens.secondaryLight,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Positioned(
            top: 12,
            right: 12,
            child: SourceBadgeChip(source: track.source),
          ),
        ],
      ],
    );

    Widget stage = AspectRatio(
      aspectRatio: widget.isFullscreen
          ? MediaQuery.sizeOf(context).aspectRatio
          : widget.aspectRatio,
      child: stageContent,
    );

    return Container(
      decoration: BoxDecoration(
        color: (canRenderNativeVideo || renderWebPlayer)
            ? Colors.black
            : Colors.transparent,
        borderRadius: BorderRadius.circular(
            widget.isFullscreen ? 0 : SonicTokens.radiusXl),
        border: widget.isVideoMode && !widget.isFullscreen
            ? Border.all(color: Colors.white.withOpacity(0.12))
            : null,
        boxShadow:
            widget.isVideoMode ? null : SonicTokens.cyanGlow(opacity: 0.18),
      ),
      child: stage,
    );
  }
}

class _EmbeddedWebVideoStage extends StatefulWidget {
  final String videoId;
  final bool isPlaying;
  final VoidCallback? onOpenBrowser;
  final bool isFullscreen;
  final VoidCallback? onToggleFullscreen;

  const _EmbeddedWebVideoStage({
    super.key,
    required this.videoId,
    this.isPlaying = true,
    this.onOpenBrowser,
    this.isFullscreen = false,
    this.onToggleFullscreen,
  });

  @override
  State<_EmbeddedWebVideoStage> createState() => _EmbeddedWebVideoStageState();
}

class WebVideoManager {
  static final WebVideoManager instance = WebVideoManager._();
  WebVideoManager._() {
    WebVideoBridge.onPlay = () {
      _controller?.runJavaScript(
          "try { window._slShouldPlay = true; var all = document.querySelectorAll('video, audio'); for (var i = 0; i < all.length; i++) { all[i].muted = false; all[i].volume = 1.0; } if (window._slSafeResume) window._slSafeResume(); else { var v = document.querySelector('video.html5-main-video') || document.querySelector('#player video') || document.querySelector('video'); if (v && v.paused) v.play(); } } catch(e){}");
    };
    WebVideoBridge.onPause = () {
      _controller?.runJavaScript(
          "try { window._slShouldPlay = false; if (window._slForcePause) window._slForcePause(); else { var all = document.querySelectorAll('video, audio'); for (var i = 0; i < all.length; i++) { all[i].muted = true; all[i].pause(); } } } catch(e){}");
    };
    WebVideoBridge.onSeek = (pos) {
      final sec = pos.inMilliseconds / 1000.0;
      _controller?.runJavaScript(
          "try { var v = document.querySelector('video.html5-main-video') || document.querySelector('#player video') || document.querySelector('video'); if (v) v.currentTime = $sec; } catch(e){}");
    };
  }

  WebViewController? _controller;
  String? _activeVideoId;
  bool _isReady = false;
  VoidCallback? _onReadyCallback;
  DateTime? _lastRecoveryTime;
  int _recoveryAttempts = 0;

  WebViewController? get controller => _controller;
  String? get activeVideoId => _activeVideoId;
  bool get isReady => _isReady;

  void recoverFromStreamError(double cur, {bool force = false}) {
    final now = DateTime.now();
    if (!force &&
        _lastRecoveryTime != null &&
        now.difference(_lastRecoveryTime!) < const Duration(seconds: 4)) {
      return;
    }
    _lastRecoveryTime = now;
    if (force) {
      _recoveryAttempts = 0;
    } else {
      _recoveryAttempts++;
    }

    if (!force && _recoveryAttempts > 5) {
      debugPrint('[WebVideo] Max recovery attempts reached for current track.');
      SonicAudioEngine.instance.setStatusBanner(
        'Lỗi luồng phát từ máy chủ. Vui lòng thử lại sau hoặc chuyển bài.',
      );
      return;
    }

    final curSec = cur.round();
    final vid = _activeVideoId;
    if (vid == null || _controller == null) return;

    debugPrint(
        '[WebVideo] Stream recovery triggered at ${curSec}s (attempt $_recoveryAttempts)...');
    SonicAudioEngine.instance
        .setStatusBanner('Đang tự động kết nối lại video...');

    final uri = curSec > 3
        ? Uri.parse('$_kWebWatchBase$vid&t=${curSec}s')
        : Uri.parse('$_kWebWatchBase$vid');

    try {
      _controller?.runJavaScript(
        "try { "
        "if (window._slLoop) clearInterval(window._slLoop); window._slLoop = null; "
        "window._slShouldPlay = false; "
        "var all = document.querySelectorAll('video'); "
        "for (var i = 0; i < all.length; i++) { all[i].pause(); all[i].muted = true; all[i].src = ''; all[i].load(); } "
        "} catch(e){}"
      );
    } catch (_) {}

    _injectCleanerScript(_controller);
    _controller?.loadRequest(uri);
    Future.delayed(const Duration(seconds: 3), () {
      SonicAudioEngine.instance.clearStatusBanner();
    });
  }

  WebViewController getOrCreateController(String videoId,
      {VoidCallback? onReady}) {
    _onReadyCallback = onReady;
    if (_controller != null) {
      if (_activeVideoId == videoId) {
        if (_isReady && onReady != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => onReady());
        }
        return _controller!;
      }

      // Re-use existing controller cleanly: immediately silence and destroy previous video media!
      _activeVideoId = videoId;
      _isReady = false;
      _recoveryAttempts = 0;
      _lastRecoveryTime = null;

      try {
        _controller!.runJavaScript(
          "try { "
          "if (window._slLoop) clearInterval(window._slLoop); window._slLoop = null; "
          "window._slShouldPlay = false; "
          "var all = document.querySelectorAll('video'); "
          "for (var i = 0; i < all.length; i++) { all[i].pause(); all[i].muted = true; all[i].src = ''; all[i].load(); } "
          "} catch(e){}"
        );
      } catch (_) {}

      _injectCleanerScript(_controller);
      _controller!.loadRequest(Uri.parse('$_kWebWatchBase$videoId'));
      return _controller!;
    }

    _activeVideoId = videoId;
    _isReady = false;
    _recoveryAttempts = 0;
    _lastRecoveryTime = null;

    late final PlatformWebViewControllerCreationParams params;
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
        mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
      );
    } else if (WebViewPlatform.instance is AndroidWebViewPlatform) {
      params = AndroidWebViewControllerCreationParams();
    } else {
      params = const PlatformWebViewControllerCreationParams();
    }

    final String mobileUserAgent = (!kIsWeb && Platform.isIOS)
        ? 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1'
        : 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

    late final WebViewController ctrl;
    ctrl = WebViewController.fromPlatformCreationParams(params)
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(mobileUserAgent)
      ..setBackgroundColor(Colors.black)
      ..addJavaScriptChannel(
        'SoniclaneBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          try {
            final data = jsonDecode(msg.message);
            if (data is Map<String, dynamic>) {
              final type = data['type'];
              if (type == 'timeupdate') {
                final cur = (data['cur'] as num?)?.toDouble() ?? 0.0;
                final dur = (data['dur'] as num?)?.toDouble() ?? 0.0;
                SonicAudioEngine.instance.syncWebPlaybackPosition(
                  Duration(milliseconds: (cur * 1000).round()),
                  duration: dur > 0
                      ? Duration(milliseconds: (dur * 1000).round())
                      : null,
                );
              } else if (type == 'video_ready') {
                _isReady = true;
                _onReadyCallback?.call();
              } else if (type == 'ended') {
                SonicAudioEngine.instance.skipToNext();
              } else if (type == 'captcha') {
                SonicAudioEngine.instance.setStatusBanner(
                  'Yêu cầu xác minh Google reCAPTCHA. Vui lòng bấm vào ô để tiếp tục.',
                );
              } else if (type == 'stream_error') {
                final cur = (data['cur'] as num?)?.toDouble() ?? 0.0;
                WebVideoManager.instance.recoverFromStreamError(cur);
              }
            }
          } catch (_) {}
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (p) {
            if (p > 50) _injectCleanerScript(ctrl);
          },
          onPageStarted: (_) {
            _injectCleanerScript(ctrl);
          },
          onPageFinished: (_) {
            _injectCleanerScript(ctrl);
            _isReady = true;
            _onReadyCallback?.call();
            if (SonicAudioEngine.instance.snapshot.isPlaying) {
              WebVideoBridge.onPlay?.call();
            }
          },
          onWebResourceError: (err) {
            debugPrint('[WebVideo] resource error: ${err.description}');
          },
        ),
      );

    if (ctrl.platform is AndroidWebViewController) {
      final androidCtrl = ctrl.platform as AndroidWebViewController;
      androidCtrl.setMediaPlaybackRequiresUserGesture(false);
    }

    _controller = ctrl;
    ctrl.loadRequest(Uri.parse('$_kWebWatchBase$videoId'));
    return ctrl;
  }

  static Future<void> _injectCleanerScript(WebViewController? ctrl) async {
    const js = """
      (function() {
        try {
          Object.defineProperty(navigator, 'webdriver', { get: function() { return false; }, configurable: true });
        } catch(e) {}

        var hasCaptcha = document.querySelector('iframe[src*="recaptcha"], .g-recaptcha, #recaptcha, form[action*="sorry"]');
        if (hasCaptcha) {
          try {
            if (window.SoniclaneBridge && !window._slCaptchaReported) {
              window._slCaptchaReported = true;
              window.SoniclaneBridge.postMessage(JSON.stringify({ type: 'captcha' }));
            }
          } catch(e) {}
          return;
        }

        // Prevent off-screen visibility auto-pauses by spoofing IntersectionObserver
        try {
          if (!window._slIOOverridden && window.IntersectionObserver) {
            window._slIOOverridden = true;
            var OrigIO = window.IntersectionObserver;
            window.IntersectionObserver = function(callback, options) {
              return new OrigIO(function(entries, observer) {
                var spoofed = entries.map(function(e) {
                  try {
                    Object.defineProperty(e, 'isIntersecting', { get: function() { return true; } });
                    Object.defineProperty(e, 'intersectionRatio', { get: function() { return 1.0; } });
                  } catch(_) {}
                  return e;
                });
                callback(spoofed, observer);
              }, options);
            };
            window.IntersectionObserver.prototype = OrigIO.prototype;
          }
        } catch(e) {}

        // Guard against unwanted UI / resize observer pauses while in active playback.
        // ONLY swallow pause during the brief window of UI layout change / fullscreen toggle!
        try {
          if (!window._slPauseGuarded) {
            window._slPauseGuarded = true;
            window._slRealPause = HTMLMediaElement.prototype.pause;
            HTMLMediaElement.prototype.pause = function() {
              var p = document.querySelector('.html5-video-player, #movie_player');
              var isAd = p && p.classList && p.classList.contains('ad-showing');
              if (!isAd && window._slShouldPlay && !this.ended && (window._slIgnorePauseTemporarily || this.readyState >= 3)) {
                return;
              }
              return window._slRealPause.apply(this, arguments);
            };
            if (HTMLVideoElement.prototype.pause && HTMLVideoElement.prototype.pause !== window._slRealPause) {
              HTMLVideoElement.prototype.pause = HTMLMediaElement.prototype.pause;
            }
          }
        } catch(e) {}

        // Force pause API for when the user explicitly pauses in Flutter
        window._slForcePause = function() {
          window._slShouldPlay = false;
          var all = document.querySelectorAll('video, audio');
          for (var i = 0; i < all.length; i++) {
            try {
              all[i].muted = true;
              if (window._slRealPause) {
                window._slRealPause.call(all[i]);
              } else {
                all[i].pause();
              }
            } catch(e) {}
          }
        };

        // Spoof document visibility so background / resize events never trigger tab hidden
        try {
          Object.defineProperty(document, 'hidden', { get: function() { return false; }, configurable: true });
          Object.defineProperty(document, 'visibilityState', { get: function() { return 'visible'; }, configurable: true });
        } catch(e) {}
        try {
          ['visibilitychange', 'webkitvisibilitychange'].forEach(function(evt) {
            window.addEventListener(evt, function(e) { e.stopImmediatePropagation(); }, true);
            document.addEventListener(evt, function(e) { e.stopImmediatePropagation(); }, true);
          });
        } catch(e) {}

        // Permanently lock out native iOS / WebKit / Android fullscreen takeover
        try {
          if (!window._slFsPrevented) {
            window._slFsPrevented = true;
            HTMLVideoElement.prototype.webkitEnterFullscreen = function() { return false; };
            HTMLVideoElement.prototype.webkitRequestFullscreen = function() { return false; };
            HTMLVideoElement.prototype.requestFullscreen = function() { return false; };
          }
        } catch(e) {}

        function applyStyle() {
          var css = 'html, body { background: #000 !important; margin: 0 !important; padding: 0 !important; overflow: hidden !important; width: 100% !important; height: 100% !important; } ytm-mobile-topbar-renderer, header, #header-bar, .mobile-topbar-header, ytm-pivot-bar-renderer, ytm-watch-metadata, ytm-slim-video-metadata-renderer, .slim-video-metadata-title, .watch-below-the-player, #below, #comments, ytm-item-section-renderer, ytm-single-column-watch-next-results-renderer, ytm-app-banner, .upsell-dialog-renderer, ytm-consent-bump-v2-renderer, .eom-dialog, #consent-bump, dialog-container, .ytp-ad-overlay-container, .ytp-ad-text, ytd-masthead, #masthead-container, #secondary, #related, ytd-merch-shelf-renderer, ytd-watch-next-secondary-results-renderer, ytm-inline-playback-renderer, .ytm-inline-player, ytm-custom-miniplayer-renderer, .video-preview, .ytp-unmute, .ytp-unmute-inner, .ytp-unmute-box, .ytp-mute-button, .ytp-volume-area, .ytp-volume-panel, .player-volume-control, .volume-slider, [aria-label*="unmute" i], [aria-label*="mute" i], [aria-label*="b\\\\u1eadt ti\\\\u1ebfng" i], [aria-label*="t\\\\u1eaft ti\\\\u1ebfng" i] { display: none !important; visibility: hidden !important; height: 0 !important; opacity: 0 !important; pointer-events: none !important; } #player-container-id, .player-container, #player, #movie_player, .html5-video-player, ytd-player { position: fixed !important; top: 0 !important; left: 0 !important; width: 100vw !important; height: 100vh !important; background: #000 !important; z-index: 99999 !important; } video, .video-stream, .html5-main-video { position: fixed !important; top: 0 !important; left: 0 !important; width: 100vw !important; height: 100vh !important; object-fit: contain !important; z-index: 100000 !important; background: #000 !important; opacity: 1 !important; visibility: visible !important; transform: translateZ(0) !important; }';
          var el = document.getElementById('sl-clean-style');
          if (!el) {
            el = document.createElement('style');
            el.id = 'sl-clean-style';
            el.textContent = css;
            var target = document.head || document.documentElement || document.body;
            if (target) target.appendChild(el);
          } else {
            el.textContent = css;
          }
        }

        applyStyle();

        function ensureInline(v) {
          if (!v) return;
          try {
            if (!v.hasAttribute('playsinline')) v.setAttribute('playsinline', '');
            if (!v.hasAttribute('webkit-playsinline')) v.setAttribute('webkit-playsinline', '');
            if (!v.hasAttribute('x5-playsinline')) v.setAttribute('x5-playsinline', '');
            v.playsInline = true;
          } catch(e) {}
        }

        if (typeof window._slShouldPlay === 'undefined') {
          window._slShouldPlay = true;
        }

        function getPrimaryVideo() {
          return document.querySelector('#player-container-id video, #player video, .html5-video-player video, video.video-stream, video');
        }

        function safeResume() {
          var v = getPrimaryVideo();
          if (!v || !window._slShouldPlay || v.ended) return;
          if (!v.paused) return;
          if (window._slResuming) return;
          window._slResuming = true;
          v.play().catch(function() {
            try {
              v.muted = true;
              v.play().then(function() {
                setTimeout(function() {
                  try { v.muted = false; v.volume = 1.0; } catch(e) {}
                }, 150);
              }).catch(function(){});
            } catch(e) {}
          }).finally(function() {
            setTimeout(function() { window._slResuming = false; }, 350);
          });
        }
        window._slSafeResume = safeResume;

        function hookVideo(v) {
          if (!v || v._slHooked) return;
          v._slHooked = true;
          ensureInline(v);
          function notifyVideoReady() {
            try {
              v.style.display = 'block';
              v.style.visibility = 'visible';
              v.style.opacity = '1';
              v.style.transform = 'translateZ(0)';
              void v.offsetHeight;
              if (window.SoniclaneBridge) {
                window.SoniclaneBridge.postMessage(JSON.stringify({ type: 'video_ready' }));
              }
              if (window._slShouldPlay && v.paused) {
                safeResume();
              }
            } catch(e) {}
          }
          function tryAutoPlay() {
            if (window._slShouldPlay && v.paused) {
              safeResume();
            }
          }
          v.addEventListener('loadedmetadata', tryAutoPlay);
          v.addEventListener('canplay', tryAutoPlay);
          v.addEventListener('loadeddata', notifyVideoReady);
          v.addEventListener('playing', notifyVideoReady);
          if (v.readyState >= 2) {
            notifyVideoReady();
          } else if (window._slShouldPlay && v.paused) {
            safeResume();
          }
          var lastReport = 0;
          v.addEventListener('timeupdate', function() {
            window._slLastTime = v.currentTime;
            var now = Date.now();
            if (now - lastReport >= 500) {
              lastReport = now;
              try {
                if (window.SoniclaneBridge) {
                  window.SoniclaneBridge.postMessage(JSON.stringify({
                    type: 'timeupdate',
                    cur: v.currentTime,
                    dur: v.duration || 0
                  }));
                }
              } catch(e) {}
            }
          });
          v.addEventListener('ended', function() {
            try {
              if (window.SoniclaneBridge) {
                window.SoniclaneBridge.postMessage(JSON.stringify({ type: 'ended' }));
              }
            } catch(e) {}
          });
        }

        var initV = getPrimaryVideo();
        if (initV) hookVideo(initV);

        function checkAndRecoverFromError() {
          var video = getPrimaryVideo();
          var hasVideoError = video && video.error;

          var errContainer = document.querySelector(
            '.ytp-error, .ytp-error-content, ytm-player-error-message-renderer, #error-screen, .player-error-message'
          );
          var hasTextError = false;
          if (!errContainer) {
            var player = document.querySelector('#player-container-id, #player, .html5-video-player');
            if (player) {
              var txt = player.innerText || '';
              if (txt.indexOf('Something went wrong') !== -1 ||
                  txt.indexOf('Refresh or try again') !== -1 ||
                  txt.indexOf('Đã xảy ra lỗi') !== -1 ||
                  txt.indexOf('Thử lại') !== -1) {
                hasTextError = true;
              }
            }
          }

          if (hasVideoError || errContainer || hasTextError) {
            if (window._slRecovering) return;
            window._slRecovering = true;

            // 1. If an on-screen retry / refresh button exists, click it first
            var retryBtn = document.querySelector(
              '.ytp-error button, ytm-player-error-message-renderer button, [aria-label*="retry" i], [aria-label*="refresh" i], [aria-label*="thử lại" i]'
            );
            if (retryBtn && retryBtn.offsetParent !== null) {
              try {
                retryBtn.click();
              } catch(e) {}
            }

            // 2. Report error and last known timestamp to Flutter bridge for reliable controller reload
            var curTime = (video && video.currentTime > 0)
              ? video.currentTime
              : (window._slLastTime || 0);

            try {
              if (window.SoniclaneBridge) {
                window.SoniclaneBridge.postMessage(JSON.stringify({
                  type: 'stream_error',
                  cur: curTime
                }));
              }
            } catch(e) {}

            setTimeout(function() {
              window._slRecovering = false;
            }, 5000);
          }
        }

        function handleAds() {
          var skipBtns = document.querySelectorAll(
            '.ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-skip-ad-button, .ytp-ad-skip-button-text, [id*="skip-button"] button'
          );
          skipBtns.forEach(function(b) {
            try { b.click(); } catch(e){}
          });

          var adEl = document.querySelector('.ad-showing, .ad-interrupting');
          if (adEl) {
            var v = getPrimaryVideo();
            if (v && v.duration && v.duration > 0 && !isNaN(v.duration)) {
              try {
                v.currentTime = v.duration - 0.1;
                v.playbackRate = 16.0;
              } catch(e) {}
            }
          }
        }

        if (!window._slLoop) {
          window._slLoop = setInterval(function() {
            try {
              var captcha = document.querySelector('iframe[src*="recaptcha"], .g-recaptcha, #recaptcha, form[action*="sorry"]');
              if (captcha) {
                try {
                  if (window.SoniclaneBridge && !window._slCaptchaReported) {
                    window._slCaptchaReported = true;
                    window.SoniclaneBridge.postMessage(JSON.stringify({ type: 'captcha' }));
                  }
                } catch(e) {}
                return;
              }

              // Detect stream errors and automatically recover
              checkAndRecoverFromError();

              applyStyle();

              // Cleanly dismiss modal dialogs without synthetic clicks that trigger reCAPTCHA
              var dialogs = document.querySelectorAll('.upsell-dialog-renderer, ytm-app-banner, ytm-consent-bump-v2-renderer, .eom-dialog, #consent-bump');
              dialogs.forEach(function(d) { try { d.remove(); } catch(e){} });

              // Permanently remove any mute/unmute overlay buttons or indicators
              var muteEls = document.querySelectorAll('.ytp-unmute, .ytp-unmute-inner, .ytp-unmute-box, .ytp-mute-button, .ytp-volume-area, [aria-label*="unmute" i], [aria-label*="mute" i], [aria-label*="b\\\\u1eadt ti\\\\u1ebfng" i], [aria-label*="t\\\\u1eaft ti\\\\u1ebfng" i]');
              muteEls.forEach(function(m) { try { m.remove(); } catch(e){} });

              // Auto-skip or fast-forward any ad cues
              handleAds();

              var video = getPrimaryVideo();
              if (video) {
                hookVideo(video);
                if (window._slShouldPlay) {
                  if (video.muted) {
                    video.muted = false;
                  }
                  video.volume = 1.0;
                }

                if (window._slShouldPlay && !video.ended) {
                  if (video.paused) {
                    safeResume();
                  } else {
                    // Stall Watchdog: if video is supposed to play but currentTime is frozen (e.g. ad boundary or buffer stall)
                    if (typeof window._slStallPos === 'undefined') {
                      window._slStallPos = video.currentTime;
                      window._slStallCount = 0;
                    } else if (Math.abs(video.currentTime - window._slStallPos) < 0.2) {
                      window._slStallCount = (window._slStallCount || 0) + 1;
                      if (window._slStallCount >= 3) { // ~4.5 seconds stuck
                        safeResume();
                        try {
                          video.play().catch(function(){});
                        } catch(e) {}
                      }
                      if (window._slStallCount >= 6) { // ~9 seconds stuck
                        window._slStallCount = 0;
                        checkAndRecoverFromError();
                      }
                    } else {
                      window._slStallPos = video.currentTime;
                      window._slStallCount = 0;
                    }
                  }
                }
              }
            } catch (e) {}
          }, 1500);

          ['click', 'touchstart', 'pointerdown'].forEach(function(evt) {
            document.addEventListener(evt, function() {
              var v = getPrimaryVideo();
              if (v) {
                hookVideo(v);
                v.muted = false;
                v.volume = 1.0;
                if (window._slShouldPlay && v.paused) {
                  safeResume();
                }
              }
            }, { passive: true });
          });
        }
      })();
    """;
    try {
      await ctrl?.runJavaScript(js);
    } catch (_) {}
  }

  void pause() {
    try {
      _controller?.runJavaScript(
          "try { window._slShouldPlay = false; if (window._slForcePause) window._slForcePause(); var all = document.querySelectorAll('video'); for (var i = 0; i < all.length; i++) { all[i].pause(); all[i].muted = true; } } catch(e){}");
    } catch (_) {}
  }

  void release() {
    try {
      _controller?.runJavaScript(
          "try { if (window._slLoop) clearInterval(window._slLoop); window._slLoop = null; if (window._slForcePause) window._slForcePause(); } catch(e){}");
      _controller?.loadRequest(Uri.parse('about:blank'));
    } catch (_) {}
    _controller = null;
    _activeVideoId = null;
    _isReady = false;
  }
}

class _EmbeddedWebVideoStageState extends State<_EmbeddedWebVideoStage> {
  WebViewController? _ctrl;
  bool _isReady = false;

  @override
  void initState() {
    super.initState();
    try {
      WakelockPlus.enable();
    } catch (_) {}
    final isAlreadyLoaded =
        WebVideoManager.instance.activeVideoId == widget.videoId &&
            WebVideoManager.instance.controller != null;
    _ctrl = WebVideoManager.instance.getOrCreateController(
      widget.videoId,
      onReady: () {
        if (mounted && !_isReady) {
          setState(() => _isReady = true);
        }
      },
    );
    _isReady = isAlreadyLoaded || WebVideoManager.instance.isReady;
    if (widget.isPlaying) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.isPlaying) {
          WebVideoBridge.onPlay?.call();
        }
      });
    }
    if (!_isReady) {
      Future.delayed(const Duration(milliseconds: 3500), () {
        if (mounted && !_isReady) {
          setState(() => _isReady = true);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant _EmbeddedWebVideoStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoId != widget.videoId) {
      if (mounted) {
        setState(() => _isReady = false);
      }
      _ctrl = WebVideoManager.instance.getOrCreateController(
        widget.videoId,
        onReady: () {
          if (mounted && !_isReady) {
            setState(() => _isReady = true);
          }
        },
      );
      _isReady = WebVideoManager.instance.isReady;
      if (!_isReady) {
        Future.delayed(const Duration(milliseconds: 3500), () {
          if (mounted && !_isReady) {
            setState(() => _isReady = true);
          }
        });
      }
    }
    if (oldWidget.isPlaying != widget.isPlaying) {
      if (widget.isPlaying) {
        WebVideoBridge.onPlay?.call();
      } else {
        WebVideoBridge.onPause?.call();
      }
    }
    if (oldWidget.isFullscreen != widget.isFullscreen && widget.isPlaying) {
      _ctrl?.runJavaScript(
          "try { var v = document.querySelector('video'); if (v && v.paused && window._slShouldPlay && window._slSafeResume) window._slSafeResume(); } catch(e){}");
    }
  }

  @override
  void dispose() {
    try {
      WakelockPlus.disable();
    } catch (_) {}
    if (!SonicAudioEngine.instance.snapshot.isVideoMode) {
      WebVideoManager.instance.pause();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    PlatformWebViewWidgetCreationParams? widgetParams;
    if (_ctrl != null) {
      if (WebViewPlatform.instance is AndroidWebViewPlatform) {
        widgetParams = AndroidWebViewWidgetCreationParams(
          controller: _ctrl!.platform,
          layoutDirection: TextDirection.ltr,
          displayWithHybridComposition: true,
        );
      } else {
        widgetParams = PlatformWebViewWidgetCreationParams(
          controller: _ctrl!.platform,
          layoutDirection: TextDirection.ltr,
        );
      }
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(
          widget.isFullscreen ? 0 : SonicTokens.radiusXl),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (widgetParams != null)
            WebViewWidget.fromPlatformCreationParams(
              key: ValueKey('webview_${widget.videoId}'),
              params: widgetParams,
            ),
          if (!_isReady)
            Container(
              color: Colors.black,
              alignment: Alignment.center,
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: SonicTokens.secondaryContainer,
                    ),
                  ),
                  SizedBox(height: 10),
                  Text(
                    'Loading Video Player...',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          if (!widget.isFullscreen && widget.onOpenBrowser != null)
            Positioned(
              top: 10,
              right: 10,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    onTap: () {
                      WebVideoManager.instance.recoverFromStreamError(
                        SonicAudioEngine.instance.snapshot.position.inSeconds.toDouble(),
                        force: true,
                      );
                    },
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.72),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: const Icon(
                        Icons.refresh_rounded,
                        size: 14,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: widget.onOpenBrowser,
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.72),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.open_in_browser_rounded,
                              size: 14, color: Colors.white),
                          SizedBox(width: 4),
                          Text(
                            'Web Browser ↗',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (!widget.isFullscreen)
            Positioned(
              bottom: 10,
              right: 10,
              child: InkWell(
                onTap: widget.onToggleFullscreen,
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.68),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white24),
                  ),
                  child: const Icon(
                    Icons.fullscreen_rounded,
                    color: Colors.white,
                    size: 24,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _WebFullscreenVideoPage extends StatefulWidget {
  final String videoId;
  const _WebFullscreenVideoPage({required this.videoId});

  static Future<void> open(BuildContext context, String videoId) {
    return Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _WebFullscreenVideoPage(videoId: videoId),
      ),
    );
  }

  @override
  State<_WebFullscreenVideoPage> createState() =>
      _WebFullscreenVideoPageState();
}

class _WebFullscreenVideoPageState extends State<_WebFullscreenVideoPage> {
  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    Future.delayed(const Duration(milliseconds: 1200), () {
      if (mounted) {
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
    });
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _EmbeddedWebVideoStage(
            videoId: widget.videoId,
            isFullscreen: true,
          ),
          Positioned(
            top: 16,
            left: 16,
            child: SafeArea(
              child: InkWell(
                onTap: () => Navigator.of(context).pop(),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.65),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white24),
                  ),
                  child: const Icon(Icons.arrow_back_rounded,
                      color: Colors.white, size: 22),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FullscreenVideoPage extends ConsumerStatefulWidget {
  final VideoController controller;
  const _FullscreenVideoPage({required this.controller});

  static Future<void> open(BuildContext context, VideoController controller) {
    return Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _FullscreenVideoPage(controller: controller),
      ),
    );
  }

  @override
  ConsumerState<_FullscreenVideoPage> createState() =>
      _FullscreenVideoPageState();
}

class _FullscreenVideoPageState extends ConsumerState<_FullscreenVideoPage> {
  bool _showControls = true;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    // After transition into landscape, allow sensor to detect portrait rotation
    Future.delayed(const Duration(milliseconds: 1200), () {
      if (mounted) {
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
    });
    _startHideTimer();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    super.dispose();
  }

  void _startHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted) {
        setState(() => _showControls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() {
      _showControls = !_showControls;
      if (_showControls) {
        _startHideTimer();
      } else {
        _hideTimer?.cancel();
      }
    });
  }

  void _onUserInteraction() {
    if (!_showControls) {
      setState(() => _showControls = true);
    }
    _startHideTimer();
  }

  @override
  Widget build(BuildContext context) {
    final orientation = MediaQuery.orientationOf(context);
    final isMobile = !kIsWeb &&
        (Platform.isAndroid || Platform.isIOS) &&
        MediaQuery.sizeOf(context).shortestSide < 600;

    // Auto-exit fullscreen when device rotates back to portrait
    if (isMobile && orientation == Orientation.portrait) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      });
    }

    final snap = ref.watch(playbackSnapshotProvider).valueOrNull ??
        SonicAudioEngine.instance.snapshot;
    final track = snap.currentTrack;
    final isPlaying = snap.isPlaying;
    final position = snap.position;
    final duration = snap.duration;

    final posMs = position.inMilliseconds.toDouble();
    final durMs = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final clampedPos = posMs.clamp(0.0, durMs);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): () =>
            SonicAudioEngine.instance.togglePlayPause(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            SonicAudioEngine.instance.seekRelative(const Duration(seconds: -10)),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            SonicAudioEngine.instance.seekRelative(const Duration(seconds: 10)),
        const SingleActivator(LogicalKeyboardKey.keyF): () {
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggleControls,
            onDoubleTap: () {
              if (Navigator.of(context).canPop()) {
                Navigator.of(context).pop();
              }
            },
            child: Stack(
          fit: StackFit.expand,
          children: [
            // Center Fullscreen Video
            Center(
              child: Video(
                controller: widget.controller,
                controls: NoVideoControls,
                pauseUponEnteringBackgroundMode: false,
                wakelock: false,
              ),
            ),

            // Animated Transparent Controls HUD
            AnimatedOpacity(
              opacity: _showControls ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 250),
              child: IgnorePointer(
                ignoring: !_showControls,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Top Bar: Exit Fullscreen button & Title
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 12),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black.withOpacity(0.65),
                              Colors.transparent,
                            ],
                          ),
                        ),
                        child: SafeArea(
                          child: Row(
                            children: [
                              InkWell(
                                onTap: () => Navigator.of(context).pop(),
                                borderRadius: BorderRadius.circular(999),
                                child: Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: Colors.black.withOpacity(0.4),
                                    shape: BoxShape.circle,
                                    border:
                                        Border.all(color: Colors.white24),
                                  ),
                                  child: const Icon(
                                    Icons.fullscreen_exit_rounded,
                                    color: Colors.white,
                                    size: 26,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      track?.title ?? 'Soniclane Video',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                        shadows: [
                                          Shadow(
                                              color: Colors.black87,
                                              blurRadius: 4),
                                        ],
                                      ),
                                    ),
                                    if (track?.artist != null &&
                                        track!.artist.isNotEmpty)
                                      Text(
                                        track.artist,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: Colors.white.withOpacity(0.75),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                          shadows: const [
                                            Shadow(
                                                color: Colors.black87,
                                                blurRadius: 4),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // Bottom Bar: Transparent Glass Controls Row (Doesn't obscure video)
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [
                              Colors.black.withOpacity(0.65),
                              Colors.transparent,
                            ],
                          ),
                        ),
                        child: SafeArea(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Slider & Time Labels
                                Row(
                                  children: [
                                    Text(
                                      MediaTrack.formatSeconds(
                                          position.inSeconds),
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        shadows: [
                                          Shadow(
                                              color: Colors.black87,
                                              blurRadius: 4),
                                        ],
                                      ),
                                    ),
                                    Expanded(
                                      child: SliderTheme(
                                        data: SliderTheme.of(context).copyWith(
                                          trackHeight: 3,
                                          thumbShape:
                                              const RoundSliderThumbShape(
                                            enabledThumbRadius: 6,
                                          ),
                                          overlayShape:
                                              const RoundSliderOverlayShape(
                                            overlayRadius: 14,
                                          ),
                                          activeTrackColor:
                                              SonicTokens.secondaryContainer,
                                          inactiveTrackColor:
                                              Colors.white.withOpacity(0.24),
                                          thumbColor: Colors.white,
                                          overlayColor: SonicTokens
                                              .secondaryContainer
                                              .withOpacity(0.2),
                                        ),
                                        child: Slider(
                                          value: clampedPos,
                                          min: 0.0,
                                          max: durMs,
                                          onChanged: (v) {
                                            _onUserInteraction();
                                            SonicAudioEngine.instance.seekTo(
                                              Duration(
                                                  milliseconds: v.round()),
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                                    Text(
                                      MediaTrack.formatSeconds(
                                          duration.inSeconds),
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        shadows: [
                                          Shadow(
                                              color: Colors.black87,
                                              blurRadius: 4),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                // Transparent Glass Controls Pill
                                Center(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 20, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withOpacity(0.35),
                                      borderRadius:
                                          BorderRadius.circular(999),
                                      border: Border.all(
                                          color:
                                              Colors.white.withOpacity(0.18)),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        // 10s Replay
                                        _FullscreenIconButton(
                                          icon: Icons.replay_10_rounded,
                                          size: 30,
                                          tooltip: 'Replay 10s',
                                          onTap: () {
                                            _onUserInteraction();
                                            SonicAudioEngine.instance
                                                .seekRelative(
                                              const Duration(seconds: -10),
                                            );
                                          },
                                        ),
                                        const SizedBox(width: 18),
                                        // Previous Video
                                        _FullscreenIconButton(
                                          icon: Icons.skip_previous_rounded,
                                          size: 34,
                                          tooltip: 'Previous Video',
                                          onTap: () {
                                            _onUserInteraction();
                                            SonicAudioEngine.instance
                                                .skipToPrevious();
                                          },
                                        ),
                                        const SizedBox(width: 18),
                                        // Play / Pause
                                        _FullscreenIconButton(
                                          icon: isPlaying
                                              ? Icons.pause_rounded
                                              : Icons.play_arrow_rounded,
                                          size: 42,
                                          isPrimary: true,
                                          tooltip:
                                              isPlaying ? 'Pause' : 'Play',
                                          onTap: () {
                                            _onUserInteraction();
                                            SonicAudioEngine.instance
                                                .togglePlayPause();
                                          },
                                        ),
                                        const SizedBox(width: 18),
                                        // Next Video
                                        _FullscreenIconButton(
                                          icon: Icons.skip_next_rounded,
                                          size: 34,
                                          tooltip: 'Next Video',
                                          onTap: () {
                                            _onUserInteraction();
                                            SonicAudioEngine.instance
                                                .skipToNext();
                                          },
                                        ),
                                        const SizedBox(width: 18),
                                        // 10s Forward
                                        _FullscreenIconButton(
                                          icon: Icons.forward_10_rounded,
                                          size: 30,
                                          tooltip: 'Forward 10s',
                                          onTap: () {
                                            _onUserInteraction();
                                            SonicAudioEngine.instance
                                                .seekRelative(
                                              const Duration(seconds: 10),
                                            );
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      ),
      ),
    );
  }
}

class _FullscreenIconButton extends StatelessWidget {
  final IconData icon;
  final double size;
  final VoidCallback onTap;
  final String tooltip;
  final bool isPrimary;

  const _FullscreenIconButton({
    required this.icon,
    required this.size,
    required this.onTap,
    required this.tooltip,
    this.isPrimary = false,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: isPrimary
              ? BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withOpacity(0.16),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.3),
                      blurRadius: 6,
                    ),
                  ],
                )
              : null,
          child: Icon(
            icon,
            size: size,
            color: Colors.white,
            shadows: const [
              Shadow(color: Colors.black87, blurRadius: 4),
            ],
          ),
        ),
      ),
    );
  }
}

class _AudioWaveformAndLyricsOverlay extends StatefulWidget {
  final MediaTrack track;
  final bool isPlaying;
  final Duration position;

  const _AudioWaveformAndLyricsOverlay({
    required this.track,
    required this.isPlaying,
    required this.position,
  });

  @override
  State<_AudioWaveformAndLyricsOverlay> createState() =>
      _AudioWaveformAndLyricsOverlayState();
}

class _AudioWaveformAndLyricsOverlayState
    extends State<_AudioWaveformAndLyricsOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _waveCtrl;
  LyricsBundle? _lyrics;
  String? _loadedTrackId;

  @override
  void initState() {
    super.initState();
    _waveCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    if (widget.isPlaying) {
      _waveCtrl.repeat();
    }
    _fetchLyricsIfNeeded();
  }

  @override
  void didUpdateWidget(covariant _AudioWaveformAndLyricsOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying != oldWidget.isPlaying) {
      if (widget.isPlaying) {
        _waveCtrl.repeat();
      } else {
        _waveCtrl.stop();
      }
    }
    if (widget.track.id != _loadedTrackId) {
      _fetchLyricsIfNeeded();
    }
  }

  Future<void> _fetchLyricsIfNeeded() async {
    final targetId = widget.track.id;
    _loadedTrackId = targetId;
    setState(() => _lyrics = null);
    final res = await LyricsService.instance.fetchLyrics(widget.track);
    if (!mounted || _loadedTrackId != targetId) return;
    setState(() => _lyrics = res);
  }

  @override
  void dispose() {
    _waveCtrl.dispose();
    super.dispose();
  }

  int _activeLyricIndex(List<LyricLine> lines, Duration pos) {
    int idx = -1;
    for (int i = 0; i < lines.length; i++) {
      if (lines[i].time <= pos + const Duration(milliseconds: 250)) {
        idx = i;
      } else {
        break;
      }
    }
    return idx;
  }

  @override
  Widget build(BuildContext context) {
    final bundle = _lyrics;
    final hasSynced = bundle != null && bundle.isSynced;

    if (hasSynced) {
      final lines = bundle.lines;
      final activeIdx = _activeLyricIndex(lines, widget.position);
      final prevLine = activeIdx > 0 ? lines[activeIdx - 1].text : null;
      final curLine = activeIdx >= 0
          ? lines[activeIdx].text
          : (lines.isNotEmpty ? lines.first.text : '');
      final nextLine =
          activeIdx + 1 < lines.length ? lines[activeIdx + 1].text : null;

      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (prevLine != null) ...[
                    Text(
                      prevLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.55),
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 6),
                  ],
                  Text(
                    curLine,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      shadows: [
                        Shadow(color: Colors.black87, blurRadius: 8),
                      ],
                    ),
                  ),
                  if (nextLine != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      nextLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: SonicTokens.secondaryLight.withOpacity(0.72),
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 6),
            _AnimatedWaveBars(
              controller: _waveCtrl,
              isPlaying: widget.isPlaying,
              height: 22,
              barCount: 22,
            ),
          ],
        ),
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: _AnimatedWaveBars(
          controller: _waveCtrl,
          isPlaying: widget.isPlaying,
          height: 54,
          barCount: 24,
        ),
      ),
    );
  }
}

class _AnimatedWaveBars extends StatelessWidget {
  final AnimationController controller;
  final bool isPlaying;
  final double height;
  final int barCount;

  const _AnimatedWaveBars({
    required this.controller,
    required this.isPlaying,
    required this.height,
    required this.barCount,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: AnimatedBuilder(
        animation: controller,
        builder: (_, __) {
          final phase = controller.value * 2 * math.pi;
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: List.generate(barCount, (i) {
              final factor = isPlaying
                  ? 0.25 +
                      0.75 *
                          ((math.sin(phase + i * 0.55) +
                                  math.cos(phase * 1.3 - i * 0.35) +
                                  2) /
                              4)
                  : 0.18 + 0.14 * ((math.sin(i * 0.8) + 1) / 2);
              final barH = (height * factor).clamp(4.0, height);
              final isAccent = i % 5 == 2;
              return Container(
                width: 4,
                height: barH,
                margin: const EdgeInsets.symmetric(horizontal: 2.5),
                decoration: BoxDecoration(
                  color: (isAccent
                          ? SonicTokens.primaryContainer
                          : SonicTokens.secondaryContainer)
                      .withOpacity(0.92),
                  borderRadius: BorderRadius.circular(99),
                ),
              );
            }),
          );
        },
      ),
    );
  }
}

class _CleanMobileTitleBlock extends ConsumerWidget {
  final MediaTrack? track;
  const _CleanMobileTitleBlock({required this.track});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final artistName = track?.artist ?? 'Soniclane Cockpit';
    final hasArtist = track != null &&
        track!.artist.isNotEmpty &&
        track!.artist != 'Unknown Artist' &&
        track!.artist != 'Soniclane Cockpit';
    final targetChannelId =
        (track != null && track!.channelId != null && track!.channelId!.isNotEmpty)
            ? track!.channelId!
            : (track?.artist.trim() ?? '');
    final isFollowed = hasArtist &&
        library.isFollowed(targetChannelId, channelName: track!.artist);

    final isMobileFullOpen = ref.watch(mobileFullPlayerOpenProvider);
    final isMobileDevice = MediaQuery.sizeOf(context).width < 700;
    if (isMobileDevice && !isMobileFullOpen) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          track?.title ?? 'Select a Track to Drive',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Flexible(
              child: GestureDetector(
                onTap: hasArtist
                    ? () => ChannelDetailScreen.open(
                          context,
                          channelId: targetChannelId,
                          channelName: track!.artist,
                          avatarUrl: track!.thumbnailUrl,
                        )
                    : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        artistName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: hasArtist
                                  ? SonicTokens.textPrimary
                                  : SonicTokens.textSecondary,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                    if (hasArtist)
                      const Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: SonicTokens.textSecondary,
                      ),
                  ],
                ),
              ),
            ),
            if (hasArtist) ...[
              const SizedBox(width: 8),
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () async {
                  final nowFollowed = await ref
                      .read(libraryProvider.notifier)
                      .toggleFollowChannel(
                        FollowedChannel(
                          channelId: targetChannelId,
                          channelName: track!.artist,
                          avatarUrl: track!.thumbnailUrl,
                          followedAt: DateTime.now(),
                        ),
                      );
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        duration: const Duration(seconds: 2),
                        content: Text(
                          nowFollowed
                              ? AppLocale.followedSuccess(track!.artist, context)
                              : AppLocale.unfollowedSuccess(track!.artist, context),
                        ),
                      ),
                    );
                  }
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: isFollowed
                        ? SonicTokens.primaryRed.withOpacity(0.18)
                        : SonicTokens.surfaceContainer,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isFollowed
                          ? SonicTokens.primaryRed
                          : SonicTokens.glassBorder,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isFollowed
                            ? Icons.check_circle_rounded
                            : Icons.add_circle_outline_rounded,
                        size: 13,
                        color: isFollowed
                            ? SonicTokens.primaryTint
                            : SonicTokens.textSecondary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        isFollowed
                            ? AppLocale.following(context)
                            : AppLocale.follow(context),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: isFollowed
                              ? SonicTokens.primaryTint
                              : SonicTokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _MobileActionStrip extends ConsumerWidget {
  final MediaTrack track;
  final PlaybackSnapshot snap;

  const _MobileActionStrip({
    required this.track,
    required this.snap,
  });

  static const _speeds = [0.75, 1.0, 1.25, 1.5, 2.0];

  void _cycleSpeed(EqSettings eq) {
    final idx = _speeds.indexWhere((s) => (s - eq.playbackSpeed).abs() < 0.05);
    final nextSpeed = _speeds[(idx + 1) % _speeds.length];
    SonicAudioEngine.instance.updateEqSettings(
      eq.copyWith(playbackSpeed: nextSpeed),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final isCachedOffline = library.offlineTracks.any((t) => t.id == track.id) ||
        track.source.isOfflineCapable;
    final speed = snap.eqSettings.playbackSpeed;

    return StreamBuilder<DownloadStatus>(
      stream: OfflineDownloadService.instance.statusStream,
      initialData: OfflineDownloadService.instance.currentStatus,
      builder: (context, dlSnap) {
        final status = dlSnap.data ?? OfflineDownloadService.instance.currentStatus;
        final progress = status.progressByTrackId[track.id];

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _ActionIconBtn(
                tooltip: 'Like',
                icon: snap.isLiked
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                active: snap.isLiked,
                activeColor: SonicTokens.primaryContainer,
                onTap: () => SonicAudioEngine.instance.toggleLikeCurrent(),
              ),
              _ActionIconBtn(
                tooltip: 'Add Playlist',
                icon: Icons.playlist_add_rounded,
                onTap: () => AddToPlaylistSheet.show(context, track),
              ),
              _ActionIconBtn(
                tooltip: 'Shuffle',
                icon: Icons.shuffle_rounded,
                active: snap.isShuffle,
                onTap: () => SonicAudioEngine.instance.toggleShuffle(),
              ),
              _ActionIconBtn(
                tooltip: 'Repeat',
                icon: Icons.repeat_rounded,
                active: snap.isRepeat,
                onTap: () => SonicAudioEngine.instance.toggleRepeat(),
              ),
              _ActionTextBtn(
                tooltip: 'Playback Speed',
                label:
                    '${speed == speed.roundToDouble() ? speed.toStringAsFixed(0) : speed}x',
                active: (speed - 1.0).abs() > 0.05,
                onTap: () => _cycleSpeed(snap.eqSettings),
              ),
              if (progress != null)
                SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        value: progress > 0 ? progress : null,
                        strokeWidth: 2.5,
                        color: SonicTokens.secondaryContainer,
                      ),
                    ),
                  ),
                )
              else
                _ActionIconBtn(
                  tooltip: isCachedOffline
                      ? AppLocale.downloadedOffline(context)
                      : AppLocale.downloadOffline(context),
                  icon: isCachedOffline
                      ? Icons.offline_pin_rounded
                      : Icons.download_for_offline_outlined,
                  active: isCachedOffline,
                  activeColor: SonicTokens.successGreen,
                  onTap: isCachedOffline
                      ? () {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                  'Đã có sẵn trên máy để nghe ngoại tuyến (0 data)'),
                            ),
                          );
                        }
                      : () async {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              duration: const Duration(seconds: 2),
                              content: Text(
                                  'Đang tải "${track.title}" về bộ nhớ máy...'),
                            ),
                          );
                          final ok = await OfflineDownloadService.instance
                              .downloadTrack(track);
                          await ref.read(libraryProvider.notifier).refresh();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  ok
                                      ? 'Đã tải thành công "${track.title}" về máy!'
                                      : 'Không thể tải bài hát này về máy.',
                                ),
                              ),
                            );
                          }
                        },
                ),
            ],
          ),
        );
      },
    );
  }
}

class _ActionIconBtn extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final bool active;
  final Color activeColor;
  final VoidCallback onTap;

  const _ActionIconBtn({
    required this.tooltip,
    required this.icon,
    this.active = false,
    this.activeColor = SonicTokens.secondaryContainer,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(
        icon,
        size: 24,
        color: active ? activeColor : SonicTokens.textSecondary,
      ),
    );
  }
}

class _ActionTextBtn extends StatelessWidget {
  final String tooltip;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ActionTextBtn({
    required this.tooltip,
    required this.label,
    this.active = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 40),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: active
                  ? SonicTokens.secondaryContainer
                  : SonicTokens.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

class _TrackTitleRow extends ConsumerWidget {
  final MediaTrack? track;
  final bool isLiked;
  final VoidCallback onLike;
  final VoidCallback? onAddPlaylist;

  const _TrackTitleRow({
    required this.track,
    required this.isLiked,
    required this.onLike,
    this.onAddPlaylist,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final artistName = track?.artist ?? 'Soniclane Cockpit';
    final hasArtist = track != null &&
        track!.artist.isNotEmpty &&
        track!.artist != 'Unknown Artist' &&
        track!.artist != 'Soniclane Cockpit';
    final targetChannelId =
        (track != null && track!.channelId != null && track!.channelId!.isNotEmpty)
            ? track!.channelId!
            : (track?.artist.trim() ?? '');
    final isFollowed = hasArtist &&
        library.isFollowed(targetChannelId, channelName: track!.artist);

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      track?.title ?? 'Select a Track to Drive',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Flexible(
                    child: GestureDetector(
                      onTap: hasArtist
                          ? () => ChannelDetailScreen.open(
                                context,
                                channelId: targetChannelId,
                                channelName: track!.artist,
                                avatarUrl: track!.thumbnailUrl,
                              )
                          : null,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              artistName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    color: hasArtist
                                        ? SonicTokens.textPrimary
                                        : SonicTokens.textSecondary,
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                          ),
                          if (hasArtist)
                            const Icon(
                              Icons.chevron_right_rounded,
                              size: 18,
                              color: SonicTokens.textSecondary,
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (hasArtist) ...[
                    const SizedBox(width: 8),
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        final nowFollowed = await ref
                            .read(libraryProvider.notifier)
                            .toggleFollowChannel(
                              FollowedChannel(
                                channelId: targetChannelId,
                                channelName: track!.artist,
                                avatarUrl: track!.thumbnailUrl,
                                followedAt: DateTime.now(),
                              ),
                            );
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              duration: const Duration(seconds: 2),
                              content: Text(
                                nowFollowed
                                    ? AppLocale.followedSuccess(track!.artist, context)
                                    : AppLocale.unfollowedSuccess(track!.artist, context),
                              ),
                            ),
                          );
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: isFollowed
                              ? SonicTokens.primaryRed.withOpacity(0.18)
                              : SonicTokens.surfaceContainer,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isFollowed
                                ? SonicTokens.primaryRed
                                : SonicTokens.glassBorder,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isFollowed
                                  ? Icons.check_circle_rounded
                                  : Icons.add_circle_outline_rounded,
                              size: 13,
                              color: isFollowed
                                  ? SonicTokens.primaryTint
                                  : SonicTokens.textSecondary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              isFollowed
                                  ? AppLocale.following(context)
                                  : AppLocale.follow(context),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: isFollowed
                                    ? SonicTokens.primaryTint
                                    : SonicTokens.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: SonicTokens.primaryContainer.withOpacity(0.2),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      track?.qualityBadge ?? 'MASTER',
                      style: const TextStyle(
                        color: SonicTokens.primaryTint,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        CockpitTouchButton(
          onTap: onLike,
          backgroundColor: Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          child: Icon(
            isLiked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            color: isLiked
                ? SonicTokens.primaryContainer
                : SonicTokens.textSecondary,
            size: 30,
          ),
        ),
        if (onAddPlaylist != null) ...[
          const SizedBox(width: 6),
          CockpitTouchButton(
            onTap: onAddPlaylist,
            backgroundColor: Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            child: const Icon(Icons.playlist_add_rounded, size: 26),
          ),
        ],
        if (track != null && track!.source == TrackSource.customStream) ...[
          const SizedBox(width: 6),
          Tooltip(
            message: 'Mở trong Web Browser',
            child: CockpitTouchButton(
              onTap: () => WebBrowserScreen.open(
                context,
                initialUrl: '$_kWebWatchBase${track!.id}',
              ),
              backgroundColor: Colors.transparent,
              borderRadius: BorderRadius.circular(999),
              child: const Icon(Icons.open_in_browser_rounded, size: 26),
            ),
          ),
        ],
      ],
    );
  }
}

class _CockpitScrubber extends StatelessWidget {
  final Duration position;
  final Duration duration;

  const _CockpitScrubber({
    required this.position,
    required this.duration,
  });

  @override
  Widget build(BuildContext context) {
    final maxMs = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final valMs = position.inMilliseconds.toDouble().clamp(0.0, maxMs);
    final remaining = (duration - position).isNegative
        ? Duration.zero
        : (duration - position);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
            activeTrackColor: SonicTokens.secondaryContainer,
            inactiveTrackColor: SonicTokens.surfaceContainer,
            thumbColor: Colors.white,
          ),
          child: SizedBox(
            height: 22,
            child: Slider(
              value: valMs,
              min: 0,
              max: maxMs,
              onChanged: (v) {
                SonicAudioEngine.instance
                    .seekTo(Duration(milliseconds: v.round()));
              },
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                MediaTrack.formatSeconds(position.inSeconds),
                style: const TextStyle(
                  fontSize: 10.5,
                  color: SonicTokens.textSecondary,
                ),
              ),
              Text(
                '-${MediaTrack.formatSeconds(remaining.inSeconds)}',
                style: const TextStyle(
                  fontSize: 10.5,
                  color: SonicTokens.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TransportCluster extends StatelessWidget {
  final PlaybackSnapshot snap;
  final double centerPlaySize;
  final bool includeShuffleRepeat;
  final double buttonMinSize;

  const _TransportCluster({
    required this.snap,
    required this.centerPlaySize,
    this.includeShuffleRepeat = true,
    this.buttonMinSize = SonicTokens.minTouchTarget,
  });

  @override
  Widget build(BuildContext context) {
    final isCompact = centerPlaySize <= 52 || buttonMinSize < 44;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        if (includeShuffleRepeat)
          CockpitTouchButton(
            onTap: () => SonicAudioEngine.instance.toggleShuffle(),
            backgroundColor: Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            minSize: buttonMinSize,
            child: Icon(
              Icons.shuffle_rounded,
              size: isCompact ? 19 : 26,
              color: snap.isShuffle
                  ? SonicTokens.secondaryContainer
                  : SonicTokens.textSecondary,
            ),
          ),
        CockpitTouchButton(
          onTap: () => SonicAudioEngine.instance
              .seekRelative(const Duration(seconds: -10)),
          backgroundColor: SonicTokens.surfaceContainer,
          borderRadius: BorderRadius.circular(999),
          minSize: buttonMinSize,
          child: Icon(Icons.replay_10_rounded, size: isCompact ? 20 : 28),
        ),
        CockpitTouchButton(
          onTap: () => SonicAudioEngine.instance.skipToPrevious(),
          backgroundColor: Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          minSize: buttonMinSize,
          child: Icon(Icons.skip_previous_rounded, size: isCompact ? 26 : 36),
        ),
        InkWell(
          onTap: () => SonicAudioEngine.instance.togglePlayPause(),
          borderRadius: BorderRadius.circular(999),
          child: Container(
            width: centerPlaySize,
            height: centerPlaySize,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  SonicTokens.primaryContainer,
                  SonicTokens.primaryRed,
                ],
              ),
              boxShadow: SonicTokens.crimsonGlow(opacity: 0.45),
            ),
            child: snap.isBuffering
                ? Center(
                    child: SizedBox(
                      width: isCompact ? 22 : 28,
                      height: isCompact ? 22 : 28,
                      child: const CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2.5),
                    ),
                  )
                : Icon(
                    snap.isPlaying
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: isCompact ? 28 : 42,
                    color: Colors.white,
                  ),
          ),
        ),
        CockpitTouchButton(
          onTap: () => SonicAudioEngine.instance.skipToNext(),
          backgroundColor: Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          minSize: buttonMinSize,
          child: Icon(Icons.skip_next_rounded, size: isCompact ? 26 : 36),
        ),
        CockpitTouchButton(
          onTap: () => SonicAudioEngine.instance
              .seekRelative(const Duration(seconds: 10)),
          backgroundColor: SonicTokens.surfaceContainer,
          borderRadius: BorderRadius.circular(999),
          minSize: buttonMinSize,
          child: Icon(Icons.forward_10_rounded, size: isCompact ? 20 : 28),
        ),
        if (includeShuffleRepeat)
          CockpitTouchButton(
            onTap: () => SonicAudioEngine.instance.toggleRepeat(),
            backgroundColor: Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            minSize: buttonMinSize,
            child: Icon(
              Icons.repeat_rounded,
              size: isCompact ? 19 : 26,
              color: snap.isRepeat
                  ? SonicTokens.secondaryContainer
                  : SonicTokens.textSecondary,
            ),
          ),
      ],
    );
  }
}

class _AudioUtilityStrip extends StatelessWidget {
  final PlaybackSnapshot snap;
  const _AudioUtilityStrip({required this.snap});

  @override
  Widget build(BuildContext context) {
    final eq = snap.eqSettings;
    final rem = snap.sleepTimerRemainingSec;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: SonicTokens.surfaceLow,
        borderRadius: BorderRadius.circular(SonicTokens.radiusXl),
        border: Border.all(color: SonicTokens.glassBorder),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          _UtilBtn(
            icon: Icons.speed_rounded,
            label: '${eq.playbackSpeed.toStringAsFixed(1)}x',
            onTap: () => EqualizerDspModal.show(context),
          ),
          _UtilBtn(
            icon: Icons.graphic_eq_rounded,
            label: eq.presetName,
            active: true,
            onTap: () => EqualizerDspModal.show(context),
          ),
          _UtilBtn(
            icon: Icons.bedtime_rounded,
            label: rem != null ? '${(rem / 60).ceil()}m' : 'Timer',
            active: rem != null,
            onTap: () => SleepTimerSheet.show(context),
          ),
        ],
      ),
    );
  }
}

class _UtilBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _UtilBtn({
    required this.icon,
    required this.label,
    this.active = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = active ? SonicTokens.secondaryContainer : SonicTokens.textSecondary;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(SonicTokens.radiusLg),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: c, size: 22),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                  color: c, fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }
}

class _QueueSidePanel extends ConsumerWidget {
  final PlaybackSnapshot snap;
  final AppSettings settings;
  final int activeTab;
  final ValueChanged<int> onTabChanged;

  const _QueueSidePanel({
    required this.snap,
    required this.settings,
    required this.activeTab,
    required this.onTabChanged,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final displayList = activeTab == 0 ? snap.queue : snap.habitSuggestions;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SonicTokens.surfaceCard,
        borderRadius: BorderRadius.circular(SonicTokens.radiusXl),
        border: Border.all(color: SonicTokens.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.playlist_play_rounded,
                  color: SonicTokens.secondaryContainer, size: 24),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Up Next • Queue',
                    style: Theme.of(context).textTheme.titleLarge),
              ),
              Text(
                '${snap.queue.length} tracks',
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Playlist vs Habit AI Tabs
          Row(
            children: [
              Expanded(
                child: _TabPill(
                  label: 'PLAYLIST (${snap.queue.length})',
                  active: activeTab == 0,
                  onTap: () => onTabChanged(0),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _TabPill(
                  label: 'HABIT AI (${snap.habitSuggestions.length})',
                  active: activeTab == 1,
                  onTap: () => onTabChanged(1),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Auto-Flow Driving Habits Toggle
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: SonicTokens.surfaceBase,
              borderRadius: BorderRadius.circular(SonicTokens.radiusLg),
            ),
            child: Row(
              children: [
                const Icon(Icons.tune_rounded,
                    size: 18, color: SonicTokens.secondaryContainer),
                const SizedBox(width: 8),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Auto-Flow: Driving Habits',
                          style: TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 13)),
                      Text('Infinite related queue for steering wheel',
                          style: TextStyle(
                              color: SonicTokens.textSecondary, fontSize: 11)),
                    ],
                  ),
                ),
                Switch(
                  value: settings.autoFlowHabits,
                  onChanged: (v) => ref
                      .read(settingsProvider.notifier)
                      .update(settings.copyWith(autoFlowHabits: v)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: displayList.isEmpty
                ? const Center(
                    child: Text(
                      'Queue will populate automatically when you play any song.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: SonicTokens.textSecondary),
                    ),
                  )
                : ListView.separated(
                    itemCount: displayList.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (_, i) {
                      final item = displayList[i];
                      final isCurrent = snap.currentTrack?.id == item.id;
                      return ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(SonicTokens.radiusLg),
                          side: BorderSide(
                            color: isCurrent
                                ? SonicTokens.activeBorderCyan
                                : Colors.transparent,
                          ),
                        ),
                        tileColor: isCurrent
                            ? SonicTokens.surfaceElevated
                            : SonicTokens.surfaceContainer,
                        leading: Text(
                          '${i + 1}'.padLeft(2, '0'),
                          style: TextStyle(
                            color: isCurrent
                                ? SonicTokens.secondaryContainer
                                : SonicTokens.textTertiary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        title: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: isCurrent
                                ? SonicTokens.secondaryLight
                                : SonicTokens.textPrimary,
                          ),
                        ),
                        subtitle: Row(
                          children: [
                            Flexible(
                              child: Text(
                                item.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 6),
                            SourceBadgeChip(
                              source: item.source,
                              customLabel: item.source.shortTag,
                            ),
                          ],
                        ),
                        trailing: Text(
                          item.formattedDuration,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        onTap: () => SonicAudioEngine.instance.playTrack(
                          item,
                          queue: snap.queue,
                          playlistName: snap.activePlaylistName,
                          playlistId: snap.activePlaylistId,
                          isTempPlaylist: snap.isTempPlaylist,
                        ),
                      );
                    },
                  ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 50,
                  child: ElevatedButton.icon(
                    onPressed: () {
                      SonicAudioEngine.instance.toggleShuffle();
                      SonicAudioEngine.instance.skipToNext();
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: SonicTokens.secondaryContainer,
                      foregroundColor: SonicTokens.surfaceBase,
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(SonicTokens.radiusLg),
                      ),
                    ),
                    icon: const Icon(Icons.shuffle_rounded, size: 18),
                    label: const Text('SMART SHUFFLE',
                        style: TextStyle(fontWeight: FontWeight.w800)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: 50,
                  child: OutlinedButton.icon(
                    onPressed: snap.queue.isNotEmpty
                        ? () => CreatePlaylistDialog.show(context,
                            initialTracks: snap.queue)
                        : null,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: SonicTokens.glassBorder),
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(SonicTokens.radiusLg),
                      ),
                    ),
                    icon: const Icon(Icons.save_alt_rounded, size: 18),
                    label: const Text('SAVE MIX'),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ActivePlaylistRow extends ConsumerWidget {
  final PlaybackSnapshot snap;

  const _ActivePlaylistRow({required this.snap});

  bool get _isPlaylistPlayback {
    final name = snap.activePlaylistName;
    return snap.isTempPlaylist ||
        snap.activePlaylistId != null ||
        (name != null &&
            name.isNotEmpty &&
            name != 'Auto-Flow Cybermix');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!_isPlaylistPlayback) return const SizedBox.shrink();

    final library = ref.watch(libraryProvider);
    HybridPlaylist? savedPl;
    if (!snap.isTempPlaylist) {
      for (final p in library.playlists) {
        if ((snap.activePlaylistId != null && p.id == snap.activePlaylistId) ||
            (snap.activePlaylistName != null &&
                p.name == snap.activePlaylistName)) {
          savedPl = p;
          break;
        }
      }
    }

    final displayName = savedPl?.name ??
        snap.activePlaylistName ??
        SonicAudioEngine.kTempNowPlayingPlaylistName;
    final tracks =
        (savedPl != null && savedPl.items.isNotEmpty) ? savedPl.items : snap.queue;

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: InkWell(
        key: const Key('now_playing_active_playlist_row'),
        onTap: () => _PlaylistTracksSheet.show(
          context,
          initialPlaylistName: displayName,
          initialPlaylistId: savedPl?.id ?? snap.activePlaylistId,
        ),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.max,
            children: [
              const Icon(
                Icons.queue_music_rounded,
                size: 18,
                color: SonicTokens.secondaryContainer,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: SonicTokens.secondaryLight,
                  ),
                ),
              ),
              if (tracks.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  '• ${tracks.length}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: SonicTokens.textTertiary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(width: 4),
              const Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: SonicTokens.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlaylistTracksSheet extends ConsumerWidget {
  final String initialPlaylistName;
  final String? initialPlaylistId;

  const _PlaylistTracksSheet({
    required this.initialPlaylistName,
    this.initialPlaylistId,
  });

  static Future<void> show(
    BuildContext context, {
    required String initialPlaylistName,
    String? initialPlaylistId,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: SonicTokens.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _PlaylistTracksSheet(
        initialPlaylistName: initialPlaylistName,
        initialPlaylistId: initialPlaylistId,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snap = ref.watch(playbackSnapshotProvider).valueOrNull ??
        SonicAudioEngine.instance.snapshot;
    final library = ref.watch(libraryProvider);

    HybridPlaylist? savedPl;
    if (!snap.isTempPlaylist) {
      final targetId = snap.activePlaylistId ?? initialPlaylistId;
      final targetName = snap.activePlaylistName ?? initialPlaylistName;
      for (final p in library.playlists) {
        if ((targetId != null && p.id == targetId) || p.name == targetName) {
          savedPl = p;
          break;
        }
      }
    }

    final displayName =
        savedPl?.name ?? snap.activePlaylistName ?? initialPlaylistName;
    final tracks =
        (savedPl != null && savedPl.items.isNotEmpty) ? savedPl.items : snap.queue;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.queue_music_rounded,
                      color: SonicTokens.secondaryContainer, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  Text(
                    '${tracks.length} tracks',
                    style: const TextStyle(
                      color: SonicTokens.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 22),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (tracks.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: Text(
                      'No tracks in this playlist.',
                      style: TextStyle(color: SonicTokens.textSecondary),
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: tracks.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (_, i) {
                      final item = tracks[i];
                      final isCurrent = snap.currentTrack?.id == item.id;
                      return ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(SonicTokens.radiusLg),
                          side: BorderSide(
                            color: isCurrent
                                ? SonicTokens.activeBorderCyan
                                : SonicTokens.glassBorder,
                          ),
                        ),
                        tileColor: isCurrent
                            ? SonicTokens.surfaceContainer
                            : SonicTokens.surfaceCard,
                        leading: isCurrent
                            ? const Icon(Icons.graphic_eq_rounded,
                                color: SonicTokens.secondaryContainer, size: 20)
                            : Text(
                                '${i + 1}'.padLeft(2, '0'),
                                style: const TextStyle(
                                  color: SonicTokens.textTertiary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                        title: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: isCurrent
                                ? SonicTokens.secondaryLight
                                : SonicTokens.textPrimary,
                          ),
                        ),
                        subtitle: Text(
                          item.durationSeconds > 0
                              ? '${item.artist} • ${item.formattedDuration}'
                              : item.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        onTap: () async {
                          Navigator.of(context).pop();
                          await SonicAudioEngine.instance.playTrack(
                            item,
                            queue: tracks,
                            playlistName: displayName,
                            playlistId: savedPl?.id ?? snap.activePlaylistId,
                            isTempPlaylist: snap.isTempPlaylist,
                            keepVideoMode: snap.isVideoMode,
                          );
                        },
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TabPill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _TabPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(SonicTokens.radiusLg),
      child: Container(
        height: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active
              ? SonicTokens.surfaceElevated
              : SonicTokens.surfaceBase,
          borderRadius: BorderRadius.circular(SonicTokens.radiusLg),
          border: Border.all(
            color: active
                ? SonicTokens.activeBorderCyan
                : SonicTokens.glassBorder,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: active ? Colors.white : SonicTokens.textSecondary,
          ),
        ),
      ),
    );
  }
}
