// SkyDock media bridge.
//
// Since macOS 15.4, MediaRemote only serves Now Playing data to Apple-signed platform
// processes. This dylib is therefore not loaded into SkyDock itself: it is loaded into
// /usr/bin/perl (a platform binary) by a tiny loader script, and reports changes to the
// app as JSON lines on stdout. All MediaRemote symbols are resolved at runtime so a
// missing or renamed symbol degrades gracefully instead of crashing.

#import <Foundation/Foundation.h>
#include <math.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include "SkyDockMediaBridge.h"

typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetIsPlayingFn)(dispatch_queue_t, void (^)(BOOL));
typedef void (*MRGetClientFn)(dispatch_queue_t, void (^)(id));
typedef NSString *(*MRClientGetStringFn)(id);
typedef Boolean (*MRSendCommandFn)(int, NSDictionary *);
typedef void (*MRSetElapsedFn)(double);

static MRRegisterFn MRRegister;
static MRGetInfoFn MRGetInfo;
static MRGetIsPlayingFn MRGetIsPlaying;
static MRGetClientFn MRGetClient;
static MRClientGetStringFn MRClientBundleID;
static MRClientGetStringFn MRClientParentBundleID;
static MRSendCommandFn MRSendCommand;
static MRSetElapsedFn MRSetElapsed;

static dispatch_queue_t gQueue;
static NSString *gLastArtworkID = nil;
static NSString *gLastLine = nil;
static BOOL gRefreshPending = NO;

static BOOL load_media_remote(void) {
    void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    if (!handle) return NO;
    MRRegister = (MRRegisterFn)dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications");
    MRGetInfo = (MRGetInfoFn)dlsym(handle, "MRMediaRemoteGetNowPlayingInfo");
    MRGetIsPlaying = (MRGetIsPlayingFn)dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    MRGetClient = (MRGetClientFn)dlsym(handle, "MRMediaRemoteGetNowPlayingClient");
    MRClientBundleID = (MRClientGetStringFn)dlsym(handle, "MRNowPlayingClientGetBundleIdentifier");
    MRClientParentBundleID = (MRClientGetStringFn)dlsym(handle, "MRNowPlayingClientGetParentAppBundleIdentifier");
    MRSendCommand = (MRSendCommandFn)dlsym(handle, "MRMediaRemoteSendCommand");
    MRSetElapsed = (MRSetElapsedFn)dlsym(handle, "MRMediaRemoteSetElapsedTime");
    return MRRegister != NULL && MRGetInfo != NULL;
}

static void emit(NSDictionary *object) {
    if (![NSJSONSerialization isValidJSONObject:object]) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!data) return;
    NSString *line = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!line || [line isEqualToString:gLastLine]) return;
    gLastLine = line;
    fprintf(stdout, "%s\n", line.UTF8String);
    fflush(stdout);
}

static id json_safe(id value) {
    if (value == nil || value == [NSNull null]) return nil;
    if ([value isKindOfClass:[NSString class]]) return value;
    if ([value isKindOfClass:[NSNumber class]]) {
        // Live streams report NaN/infinite durations; JSON can't encode those (and would throw).
        return isfinite([(NSNumber *)value doubleValue]) ? value : nil;
    }
    if ([value isKindOfClass:[NSDate class]]) return @([(NSDate *)value timeIntervalSince1970]);
    return [value description];
}

static void publish(NSDictionary *info, BOOL playing, NSString *bundleID) {
    if (info == nil || info.count == 0) {
        gLastArtworkID = nil;
        emit(@{ @"type": @"empty" });
        return;
    }
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"type"] = @"info";
    NSDictionary<NSString *, NSString *> *keys = @{
        @"title": @"kMRMediaRemoteNowPlayingInfoTitle",
        @"artist": @"kMRMediaRemoteNowPlayingInfoArtist",
        @"album": @"kMRMediaRemoteNowPlayingInfoAlbum",
        @"duration": @"kMRMediaRemoteNowPlayingInfoDuration",
        @"elapsed": @"kMRMediaRemoteNowPlayingInfoElapsedTime",
        @"rate": @"kMRMediaRemoteNowPlayingInfoPlaybackRate",
        @"timestamp": @"kMRMediaRemoteNowPlayingInfoTimestamp",
        @"itemID": @"kMRMediaRemoteNowPlayingInfoUniqueIdentifier",
        @"contentID": @"kMRMediaRemoteNowPlayingInfoContentItemIdentifier",
    };
    for (NSString *key in keys) {
        id value = json_safe(info[keys[key]]);
        if (value) out[key] = value;
    }
    out[@"playing"] = @(playing);
    if (bundleID.length > 0) out[@"bundle"] = bundleID;

    NSData *artwork = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    if ([artwork isKindOfClass:[NSData class]] && artwork.length > 0) {
        NSString *artworkID = [NSString stringWithFormat:@"%lu-%@-%@", (unsigned long)artwork.length,
                               out[@"title"] ?: @"", out[@"album"] ?: @""];
        out[@"artworkId"] = artworkID;
        if (![artworkID isEqualToString:gLastArtworkID]) {
            // Only ship the (potentially large) image when it changes.
            if (artwork.length <= 4 * 1024 * 1024) {
                out[@"artwork"] = [artwork base64EncodedStringWithOptions:0];
            }
            gLastArtworkID = artworkID;
        }
    }
    emit(out);
}

static void refresh(void) {
    if (gRefreshPending) return;
    gRefreshPending = YES;
    // Coalesce notification bursts (track changes fire several at once).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(60 * NSEC_PER_MSEC)), gQueue, ^{
        gRefreshPending = NO;
        MRGetInfo(gQueue, ^(NSDictionary *info) {
            void (^finish)(BOOL, NSString *) = ^(BOOL playing, NSString *bundleID) {
                publish(info, playing, bundleID);
            };
            void (^withPlaying)(BOOL) = ^(BOOL playing) {
                if (MRGetClient && MRClientBundleID) {
                    MRGetClient(gQueue, ^(id client) {
                        NSString *bundleID = nil;
                        if (client) {
                            if (MRClientParentBundleID) bundleID = MRClientParentBundleID(client);
                            if (bundleID.length == 0) bundleID = MRClientBundleID(client);
                        }
                        finish(playing, bundleID);
                    });
                } else {
                    finish(playing, nil);
                }
            };
            if (MRGetIsPlaying) {
                MRGetIsPlaying(gQueue, ^(BOOL playing) { withPlaying(playing); });
            } else {
                NSNumber *rate = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
                withPlaying(rate.doubleValue > 0);
            }
        });
    });
}

static void read_commands(void) {
    // Commands arrive on stdin. EOF means the app went away: exit with it.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        char buffer[256];
        while (fgets(buffer, sizeof(buffer), stdin) != NULL) {
            NSString *line = [[NSString stringWithUTF8String:buffer]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([line hasPrefix:@"cmd "] && MRSendCommand) {
                int command = [[line substringFromIndex:4] intValue];
                if (command >= 0 && command < 200) MRSendCommand(command, nil);
            } else if ([line hasPrefix:@"seek "] && MRSetElapsed) {
                double seconds = [[line substringFromIndex:5] doubleValue];
                if (seconds >= 0) MRSetElapsed(seconds);
            } else if ([line isEqualToString:@"refresh"]) {
                dispatch_async(gQueue, ^{ refresh(); });
            }
        }
        exit(0);
    });
}

void skydock_bridge_main(void *interpreter, void *cv) {
    (void)interpreter;
    (void)cv;
    @autoreleasepool {
        const char *raw = getenv("SKYDOCK_BRIDGE_COMMAND");
        NSString *command = raw ? [NSString stringWithUTF8String:raw] : @"stream";
        setvbuf(stdout, NULL, _IOLBF, 0);

        if (!load_media_remote()) {
            fprintf(stderr, "MediaRemote unavailable\n");
            exit(2);
        }
        gQueue = dispatch_queue_create("app.skydock.media-bridge", DISPATCH_QUEUE_SERIAL);

        if ([command isEqualToString:@"test"]) {
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            __block BOOL answered = NO;
            MRGetInfo(gQueue, ^(NSDictionary *info) {
                (void)info;
                answered = YES;
                dispatch_semaphore_signal(done);
            });
            dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)));
            fprintf(stdout, "{\"type\":\"test\",\"ok\":%s}\n", answered ? "true" : "false");
            fflush(stdout);
            exit(answered ? 0 : 3);
        }

        MRRegister(gQueue);
        NSArray<NSString *> *names = @[
            @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationClientStateDidChange",
            @"kMRNowPlayingPlaybackQueueChangedNotification",
        ];
        for (NSString *name in names) {
            [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil
                                                          usingBlock:^(NSNotification *note) {
                (void)note;
                dispatch_async(gQueue, ^{ refresh(); });
            }];
        }
        read_commands();
        dispatch_async(gQueue, ^{ refresh(); });
        // Safety net for players that update position without notifications.
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gQueue);
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), 15 * NSEC_PER_SEC, 2 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(timer, ^{ refresh(); });
        dispatch_resume(timer);
        CFRunLoopRun();
        exit(0);
    }
}
