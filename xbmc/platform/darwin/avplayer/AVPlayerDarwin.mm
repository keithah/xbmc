/*
 *  Copyright (C) 2026 Team Kodi
 *  This file is part of Kodi - https://kodi.tv
 *
 *  SPDX-License-Identifier: GPL-2.0-or-later
 *  See LICENSES/README.md for more information.
 */

#include "AVPlayerDarwin.h"

#include "FairPlayConfig.h"
#import "FairPlayKeySession.h"
#include "FileItem.h"
#include "ServiceBroker.h"
#include "URL.h"
#include "cores/DataCacheCore.h"
#include "messaging/ApplicationMessenger.h"
#include "settings/AdvancedSettings.h"
#include "settings/SettingsComponent.h"
#include "utils/log.h"

#include <algorithm>
#include <atomic>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#import <AVFoundation/AVFoundation.h>

#if defined(TARGET_DARWIN_OSX)
#import <AppKit/AppKit.h>
#elif defined(TARGET_DARWIN_TVOS)
#import "platform/darwin/tvos/XBMCController.h"
#else
#import "platform/darwin/ios/XBMCController.h"
#endif

namespace
{
constexpr const char* PROP_MANIFEST_HEADERS = "inputstream.adaptive.manifest_headers";
constexpr const char* PROP_STREAM_HEADERS = "inputstream.adaptive.stream_headers";

struct MediaOption
{
  std::string name;
  std::string language;
};

void RunOnMain(dispatch_block_t block)
{
  if (NSThread.isMainThread)
    block();
  else
    dispatch_sync(dispatch_get_main_queue(), block);
}

std::vector<MediaOption> ToOptions(AVMediaSelectionGroup* group)
{
  std::vector<MediaOption> options;
  for (AVMediaSelectionOption* option in group.options)
  {
    MediaOption mediaOption;
    mediaOption.name = option.displayName.UTF8String ?: "";
    mediaOption.language = option.extendedLanguageTag.UTF8String ?: "";
    options.emplace_back(std::move(mediaOption));
  }
  return options;
}
} // namespace

#if defined(TARGET_DARWIN_OSX)
// Input stays with the Kodi view underneath.
@interface KODIAVPlayerView : NSView
@end

@implementation KODIAVPlayerView
- (NSView*)hitTest:(NSPoint)point
{
  return nil;
}
@end
#endif

@interface KODIAVPlayerController : NSObject

@property(nonatomic, readonly) AVPlayer* player;
@property(nonatomic, readonly) AVPlayerItem* item;
@property(nonatomic, copy) void (^onReady)(void);
@property(nonatomic, copy) void (^onEnded)(void);
@property(nonatomic, copy) void (^onFailed)(NSError* error);
@property(nonatomic, copy) void (^onTime)(int64_t current, int64_t total);

- (instancetype)initWithURL:(NSURL*)url
                    headers:(NSDictionary<NSString*, NSString*>*)headers
                 keySession:(KODIFairPlayKeySession*)keySession;
- (void)start;
- (void)stop;
- (AVMediaSelectionGroup*)groupForCharacteristic:(AVMediaCharacteristic)characteristic;

@end

@implementation KODIAVPlayerController
{
  KODIFairPlayKeySession* m_keySession;
  AVPlayerLayer* m_layer;
  id m_timeObserver;
  bool m_observing;
#if defined(TARGET_DARWIN_OSX)
  KODIAVPlayerView* m_view;
#else
  UIView* m_glView;
#endif
}

- (instancetype)initWithURL:(NSURL*)url
                    headers:(NSDictionary<NSString*, NSString*>*)headers
                 keySession:(KODIFairPlayKeySession*)keySession
{
  self = [super init];
  if (self)
  {
    m_keySession = keySession;
    // Undocumented, but the only way to set request headers for playlists and segments.
    NSDictionary* options = headers.count ? @{@"AVURLAssetHTTPHeaderFieldsKey" : headers} : nil;
    AVURLAsset* asset = [AVURLAsset URLAssetWithURL:url options:options];
    [m_keySession addAsset:asset];
    _item = [AVPlayerItem playerItemWithAsset:asset];
    _player = [AVPlayer playerWithPlayerItem:_item];
  }
  return self;
}

- (void)start
{
  m_layer = [AVPlayerLayer playerLayerWithPlayer:_player];
  m_layer.videoGravity = AVLayerVideoGravityResizeAspect;

#if defined(TARGET_DARWIN_OSX)
  NSView* content = nil;
  for (NSWindow* window in NSApp.windows)
  {
    if ([window.contentView isKindOfClass:NSClassFromString(@"OSXGLView")])
      content = window.contentView;
  }
  m_view = [[KODIAVPlayerView alloc] initWithFrame:content.bounds];
  m_view.layer = m_layer;
  m_view.wantsLayer = YES;
  m_view.layer.backgroundColor = NSColor.blackColor.CGColor;
  m_view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [content addSubview:m_view];
#else
  UIView* root = g_xbmcController.view;
  for (UIView* view in root.subviews)
  {
    if ([view.layer isKindOfClass:CAEAGLLayer.class])
      m_glView = view;
  }
  m_layer.frame = root.bounds;
  if (m_glView)
  {
    [root.layer insertSublayer:m_layer below:m_glView.layer];
    m_glView.opaque = NO;
    m_glView.layer.opaque = NO;
  }
  else
    [root.layer addSublayer:m_layer];
#endif

  [_item addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionNew context:nil];
  [_player addObserver:self
            forKeyPath:@"outputObscuredDueToInsufficientExternalProtection"
               options:NSKeyValueObservingOptionInitial
               context:nil];
  m_observing = true;
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(itemDidEnd:)
                                             name:AVPlayerItemDidPlayToEndTimeNotification
                                           object:_item];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(itemDidFail:)
                                             name:AVPlayerItemFailedToPlayToEndTimeNotification
                                           object:_item];

  __weak KODIAVPlayerController* weakSelf = self;
  m_timeObserver = [_player
      addPeriodicTimeObserverForInterval:CMTimeMake(1, 4)
                                   queue:dispatch_get_main_queue()
                              usingBlock:^(CMTime time) {
                                KODIAVPlayerController* strongSelf = weakSelf;
                                if (!strongSelf || !strongSelf.onTime)
                                  return;
                                const CMTime duration = strongSelf.item.duration;
                                strongSelf.onTime(
                                    static_cast<int64_t>(CMTimeGetSeconds(time) * 1000),
                                    CMTIME_IS_NUMERIC(duration)
                                        ? static_cast<int64_t>(CMTimeGetSeconds(duration) * 1000)
                                        : 0);
                              }];
}

- (void)stop
{
  if (m_timeObserver)
  {
    [_player removeTimeObserver:m_timeObserver];
    m_timeObserver = nil;
  }
  if (m_observing)
  {
    [_item removeObserver:self forKeyPath:@"status"];
    [_player removeObserver:self forKeyPath:@"outputObscuredDueToInsufficientExternalProtection"];
    m_observing = false;
  }
  [NSNotificationCenter.defaultCenter removeObserver:self];
  self.onReady = nil;
  self.onEnded = nil;
  self.onFailed = nil;
  self.onTime = nil;

  [_player pause];
  [_player replaceCurrentItemWithPlayerItem:nil];
  [m_keySession invalidate];

#if defined(TARGET_DARWIN_OSX)
  [m_view removeFromSuperview];
  m_view = nil;
#else
  [m_layer removeFromSuperlayer];
  if (m_glView)
  {
    m_glView.layer.opaque = YES;
    m_glView.opaque = YES;
    m_glView = nil;
  }
#endif
  m_layer = nil;
}

- (AVMediaSelectionGroup*)groupForCharacteristic:(AVMediaCharacteristic)characteristic
{
  return [_item.asset mediaSelectionGroupForMediaCharacteristic:characteristic];
}

- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id>*)change
                       context:(void*)context
{
  if (object == _player)
  {
    // Screen sharing and unprotected displays make the system blank the video.
    CLog::Log(LOGINFO, "CAVPlayerDarwin: video output obscured by content protection: {}",
              _player.outputObscuredDueToInsufficientExternalProtection ? "yes" : "no");
    return;
  }

  dispatch_async(dispatch_get_main_queue(), ^{
    if (self.item.status == AVPlayerItemStatusReadyToPlay && self.onReady)
    {
      self.onReady();
      self.onReady = nil;
    }
    else if (self.item.status == AVPlayerItemStatusFailed && self.onFailed)
      self.onFailed(self.item.error);
  });
}

- (void)itemDidEnd:(NSNotification*)notification
{
  if (self.onEnded)
    self.onEnded();
}

- (void)itemDidFail:(NSNotification*)notification
{
  if (self.onFailed)
    self.onFailed(notification.userInfo[AVPlayerItemFailedToPlayToEndTimeErrorKey]);
}

@end

struct CAVPlayerDarwin::Impl
{
  KODIAVPlayerController* controller{nil};
  std::atomic<bool> playing{false};
  std::atomic<bool> paused{false};
  std::atomic<int64_t> time{0};
  std::atomic<int64_t> totalTime{0};

  std::mutex optionsMutex;
  std::vector<MediaOption> audio;
  std::vector<MediaOption> subtitles;
  int audioIndex{-1};
  int subtitleIndex{-1};

  void Select(AVMediaCharacteristic characteristic, int index)
  {
    KODIAVPlayerController* target = controller;
    dispatch_async(dispatch_get_main_queue(), ^{
      AVMediaSelectionGroup* group = [target groupForCharacteristic:characteristic];
      if (!group)
        return;
      AVMediaSelectionOption* option = nil;
      if (index >= 0 && index < static_cast<int>(group.options.count))
        option = group.options[index];
      [target.item selectMediaOption:option inMediaSelectionGroup:group];
    });
  }

  void SeekTo(int64_t ms)
  {
    KODIAVPlayerController* target = controller;
    dispatch_async(dispatch_get_main_queue(), ^{
      [target.player seekToTime:CMTimeMake(ms, 1000)];
    });
  }
};

CAVPlayerDarwin::CAVPlayerDarwin(IPlayerCallback& callback)
  : IPlayer(callback),
    m_impl(std::make_unique<Impl>())
{
}

CAVPlayerDarwin::~CAVPlayerDarwin()
{
  CloseFile();
}

bool CAVPlayerDarwin::Handles(const CFileItem& item)
{
  return KODI::DARWIN::FairPlayConfig::FromItem(item).has_value();
}

bool CAVPlayerDarwin::OpenFile(const CFileItem& file, const CPlayerOptions& options)
{
  CloseFile();

  const auto config = KODI::DARWIN::FairPlayConfig::FromItem(file);
  if (!config)
  {
    CLog::Log(LOGERROR, "CAVPlayerDarwin: no FairPlay configuration on the item");
    return false;
  }

  const CURL url(file.GetDynPath());
  std::map<std::string, std::string> headers;
  url.GetProtocolOptions(headers);
  for (const char* property : {PROP_MANIFEST_HEADERS, PROP_STREAM_HEADERS})
  {
    for (const auto& [name, value] :
         KODI::DARWIN::ParseHeaderString(file.GetProperty(property).asString()))
      headers[name] = value;
  }

  NSMutableDictionary<NSString*, NSString*>* nsHeaders = [NSMutableDictionary dictionary];
  for (const auto& [name, value] : headers)
    nsHeaders[@(name.c_str())] = @(value.c_str());

  NSURL* nsUrl = [NSURL URLWithString:@(url.GetWithoutOptions().c_str())];
  if (!nsUrl)
  {
    CLog::Log(LOGERROR, "CAVPlayerDarwin: invalid URL");
    return false;
  }

  Impl* impl = m_impl.get();
  IPlayerCallback* callback = &m_callback;
  const CFileItem item(file);
  const double startTime = options.starttime;

  RunOnMain(^{
    KODIFairPlayKeySession* keySession = [[KODIFairPlayKeySession alloc] initWithConfig:*config];
    KODIAVPlayerController* controller = [[KODIAVPlayerController alloc] initWithURL:nsUrl
                                                                             headers:nsHeaders
                                                                          keySession:keySession];
    __weak KODIAVPlayerController* weakController = controller;

    controller.onReady = ^{
      KODIAVPlayerController* ready = weakController;
      if (!ready)
        return;
      AVMediaSelectionGroup* audio = [ready groupForCharacteristic:AVMediaCharacteristicAudible];
      AVMediaSelectionGroup* subtitles =
          [ready groupForCharacteristic:AVMediaCharacteristicLegible];
      AVMediaSelection* selection = ready.item.currentMediaSelection;
      AVMediaSelectionOption* audioOption =
          audio ? [selection selectedMediaOptionInMediaSelectionGroup:audio] : nil;
      AVMediaSelectionOption* subtitleOption =
          subtitles ? [selection selectedMediaOptionInMediaSelectionGroup:subtitles] : nil;
      {
        std::unique_lock lock(impl->optionsMutex);
        impl->audio = ToOptions(audio);
        impl->subtitles = ToOptions(subtitles);
        impl->audioIndex =
            audioOption ? static_cast<int>([audio.options indexOfObject:audioOption]) : -1;
        impl->subtitleIndex =
            subtitleOption ? static_cast<int>([subtitles.options indexOfObject:subtitleOption])
                           : -1;
      }
      if (startTime > 0)
        [ready.player seekToTime:CMTimeMakeWithSeconds(startTime, 1000)];
      [ready.player play];
      callback->OnAVStarted(item);
    };
    controller.onEnded = ^{
      impl->playing = false;
      callback->OnPlayBackEnded();
    };
    controller.onFailed = ^(NSError* error) {
      CLog::Log(LOGERROR, "CAVPlayerDarwin: playback failed: {}",
                error ? error.description.UTF8String : "unknown error");
      impl->playing = false;
      callback->OnPlayBackError();
    };
    controller.onTime = ^(int64_t current, int64_t total) {
      impl->time = current;
      impl->totalTime = total;
      CServiceBroker::GetDataCacheCore().SetPlayTimes(0, current, 0, total);
    };

    impl->controller = controller;
    [controller start];
  });

  m_impl->playing = true;
  m_impl->paused = false;
#if defined(TARGET_DARWIN_EMBEDDED)
  CServiceBroker::GetDataCacheCore().SetVideoRender(true);
#endif
  CServiceBroker::GetDataCacheCore().SetSpeed(1.0f, 1.0f);
  m_callback.OnPlayBackStarted(file);
  CServiceBroker::GetAppMessenger()->PostMsg(TMSG_SWITCHTOFULLSCREEN);
  return true;
}

bool CAVPlayerDarwin::CloseFile(bool reopen)
{
  if (!m_impl->controller)
    return true;

  Impl* impl = m_impl.get();
  RunOnMain(^{
    [impl->controller stop];
    impl->controller = nil;
  });

  {
    std::unique_lock lock(m_impl->optionsMutex);
    m_impl->audio.clear();
    m_impl->subtitles.clear();
    m_impl->audioIndex = -1;
    m_impl->subtitleIndex = -1;
  }

  CServiceBroker::GetDataCacheCore().Reset();
  if (m_impl->playing.exchange(false))
    m_callback.OnPlayBackStopped();
  return true;
}

bool CAVPlayerDarwin::IsPlaying() const
{
  return m_impl->playing;
}

void CAVPlayerDarwin::Pause()
{
  SetSpeed(m_impl->paused ? 1.0f : 0.0f);
}

void CAVPlayerDarwin::SetSpeed(float speed)
{
  if (!m_impl->controller)
    return;

  const bool wasPaused = m_impl->paused.exchange(speed == 0.0f);
  KODIAVPlayerController* controller = m_impl->controller;
  dispatch_async(dispatch_get_main_queue(), ^{
    controller.player.rate = speed;
  });
  CServiceBroker::GetDataCacheCore().SetSpeed(1.0f, speed);

  if (speed == 0.0f && !wasPaused)
    m_callback.OnPlayBackPaused();
  else if (speed != 0.0f && wasPaused)
    m_callback.OnPlayBackResumed();
}

void CAVPlayerDarwin::Seek(bool bPlus, bool bLargeStep, bool bChapterOverride)
{
  const auto advancedSettings = CServiceBroker::GetSettingsComponent()->GetAdvancedSettings();
  int seconds;
  if (bLargeStep)
    seconds = bPlus ? advancedSettings->m_videoTimeSeekForwardBig
                    : advancedSettings->m_videoTimeSeekBackwardBig;
  else
    seconds = bPlus ? advancedSettings->m_videoTimeSeekForward
                    : advancedSettings->m_videoTimeSeekBackward;
  SeekTimeRelative(static_cast<int64_t>(seconds) * 1000);
}

void CAVPlayerDarwin::SeekPercentage(float fPercent)
{
  SeekTime(static_cast<int64_t>(m_impl->totalTime * static_cast<double>(fPercent) / 100.0));
}

void CAVPlayerDarwin::SeekTime(int64_t iTime)
{
  if (!m_impl->controller)
    return;

  const int64_t offset = iTime - m_impl->time;
  m_impl->SeekTo(iTime);
  m_impl->time = iTime;
  CServiceBroker::GetDataCacheCore().SeekFinished(offset);
  m_callback.OnPlayBackSeek(iTime, offset);
}

bool CAVPlayerDarwin::SeekTimeRelative(int64_t iTime)
{
  SeekTime(std::max<int64_t>(0, m_impl->time + iTime));
  return true;
}

void CAVPlayerDarwin::SetMute(bool bOnOff)
{
  KODIAVPlayerController* controller = m_impl->controller;
  dispatch_async(dispatch_get_main_queue(), ^{
    controller.player.muted = bOnOff;
  });
}

void CAVPlayerDarwin::SetVolume(float volume)
{
  KODIAVPlayerController* controller = m_impl->controller;
  dispatch_async(dispatch_get_main_queue(), ^{
    controller.player.volume = volume;
  });
}

int CAVPlayerDarwin::GetAudioStreamCount() const
{
  std::unique_lock lock(m_impl->optionsMutex);
  return static_cast<int>(m_impl->audio.size());
}

int CAVPlayerDarwin::GetAudioStream()
{
  std::unique_lock lock(m_impl->optionsMutex);
  return m_impl->audioIndex;
}

void CAVPlayerDarwin::SetAudioStream(int iStream)
{
  {
    std::unique_lock lock(m_impl->optionsMutex);
    if (iStream < 0 || iStream >= static_cast<int>(m_impl->audio.size()))
      return;
    m_impl->audioIndex = iStream;
  }
  m_impl->Select(AVMediaCharacteristicAudible, iStream);
}

void CAVPlayerDarwin::GetAudioStreamInfo(int index, AudioStreamInfo& info) const
{
  std::unique_lock lock(m_impl->optionsMutex);
  if (index == CURRENT_STREAM)
    index = m_impl->audioIndex;
  if (index < 0 || index >= static_cast<int>(m_impl->audio.size()))
    return;
  info.valid = true;
  info.name = m_impl->audio[index].name;
  info.language = KODI::LANGUAGE::CLanguageTag::Parse(m_impl->audio[index].language);
}

int CAVPlayerDarwin::GetSubtitleCount() const
{
  std::unique_lock lock(m_impl->optionsMutex);
  return static_cast<int>(m_impl->subtitles.size());
}

int CAVPlayerDarwin::GetSubtitle()
{
  std::unique_lock lock(m_impl->optionsMutex);
  return m_impl->subtitleIndex;
}

void CAVPlayerDarwin::SetSubtitle(int iStream)
{
  {
    std::unique_lock lock(m_impl->optionsMutex);
    if (iStream < 0 || iStream >= static_cast<int>(m_impl->subtitles.size()))
      return;
    m_impl->subtitleIndex = iStream;
  }
  m_impl->Select(AVMediaCharacteristicLegible, iStream);
}

void CAVPlayerDarwin::GetSubtitleStreamInfo(int index, SubtitleStreamInfo& info) const
{
  std::unique_lock lock(m_impl->optionsMutex);
  if (index == CURRENT_STREAM)
    index = m_impl->subtitleIndex;
  if (index < 0 || index >= static_cast<int>(m_impl->subtitles.size()))
    return;
  info.valid = true;
  info.name = m_impl->subtitles[index].name;
  info.language = KODI::LANGUAGE::CLanguageTag::Parse(m_impl->subtitles[index].language);
}

bool CAVPlayerDarwin::GetSubtitleVisible() const
{
  std::unique_lock lock(m_impl->optionsMutex);
  return m_impl->subtitleIndex >= 0;
}

void CAVPlayerDarwin::SetSubtitleVisible(bool bVisible)
{
  int index = -1;
  {
    std::unique_lock lock(m_impl->optionsMutex);
    if (bVisible && !m_impl->subtitles.empty())
      index = 0;
    m_impl->subtitleIndex = index;
  }
  m_impl->Select(AVMediaCharacteristicLegible, index);
}
