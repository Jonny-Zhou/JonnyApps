//
//  MimicGuestLauncher.m
//  MimicStore
//
//  MimicStore — 以 TrollStore 式面板管理客体应用的容器
//  Copyright (C) 2026 Jonny
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU Affero General Public License for more details.
//
//  启动链路：NSExtension extensionWithIdentifier: 找 LiveProcess.appex →
//  beginExtensionRequestWithInputItems: 传客体信息 → pidForRequestIdentifier:
//  取进程 pid → MimicSceneHost 按 pid 托管 scene → 摘掉扩展在宿主通知中心
//  注册的生命周期观察者，避免客体场景把宿主的激活/后台事件串话。
//

#import "MimicGuestLauncher.h"
#import "MimicSceneHost.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <signal.h>

// NSExtension 的宿主侧私有方法（取 pid、杀进程、取消请求）。
// iOS SDK 不公开宿主侧 NSExtension 类，这里按运行时 ABI 自行声明。
@interface NSExtension : NSObject
+ (instancetype)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
@property (nonatomic, copy) NSArray<NSString *> *preferredLanguages;
@property (nonatomic, copy) void (^requestCancellationBlock)(NSUUID *requestIdentifier, NSError *error);
@property (nonatomic, copy) void (^requestInterruptionBlock)(NSUUID *requestIdentifier);
- (void)beginExtensionRequestWithInputItems:(NSArray *)inputItems completion:(void (^)(NSUUID *requestIdentifier))completionHandler;
- (pid_t)pidForRequestIdentifier:(NSUUID *)identifier;
- (void)_kill:(int)signal;
- (void)cancelExtensionRequestWithError:(NSError *)error;
@end

@interface MimicGuestSession : NSObject
@property (nonatomic, strong) NSExtension *extension;
@property (nonatomic, strong) NSUUID *requestID;
@property (nonatomic, strong) MimicSceneHost *sceneHost;
@property (nonatomic, assign) pid_t pid;
@end

@implementation MimicGuestSession
@end

@interface MimicGuestLauncher ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, MimicGuestSession *> *sessions;
@end

static NSError *MimicLauncherError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"MimicGuestLauncher" code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @""}];
}

@implementation MimicGuestLauncher

+ (instancetype)shared {
    static MimicGuestLauncher *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _sessions = [NSMutableDictionary dictionary];
    }
    return self;
}

/// LiveProcess 扩展的 Bundle ID：优先读包内 LiveProcess.appex 的实际标识
///（SideStore 重签不会改扩展 BID，但读实际值最稳），读不到用约定值兜底。
- (NSString *)liveProcessExtensionIdentifier {
    NSString *plugInsPath = NSBundle.mainBundle.builtInPlugInsPath;
    if (plugInsPath.length) {
        NSString *appexPath = [plugInsPath stringByAppendingPathComponent:@"LiveProcess.appex"];
        NSBundle *bundle = [NSBundle bundleWithPath:appexPath];
        if (bundle.bundleIdentifier.length) return bundle.bundleIdentifier;
    }
    return @"com.jonny.mimicstore.LiveProcess";
}

- (void)launchGuestWithInfo:(NSDictionary *)info
                 completion:(void (^)(NSNumber *_Nullable, NSError *_Nullable))completion {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self launchGuestWithInfo:info completion:completion];
        });
        return;
    }

    NSString *guestID = info[@"guestID"];
    if (![guestID isKindOfClass:NSString.class] || !guestID.length) {
        if (completion) completion(nil, MimicLauncherError(1, @"启动客体失败：缺少 guestID"));
        return;
    }

    MimicGuestSession *existing = self.sessions[guestID];
    if (existing) {
        if (completion) completion(@(existing.pid), nil);
        return;
    }

    NSString *extensionID = [self liveProcessExtensionIdentifier];
    NSError *extensionError = nil;
    NSExtension *extension = [NSExtension extensionWithIdentifier:extensionID error:&extensionError];
    if (!extension) {
        if (completion) {
            completion(nil, MimicLauncherError(2, [NSString stringWithFormat:
                @"找不到 LiveProcess 扩展（%@），请确认 MimicStore 安装完整后重试", extensionID]));
        }
        return;
    }

    // guestID 只在宿主侧做会话键，传给扩展的 userInfo 不带它。
    NSMutableDictionary *userInfo = [info mutableCopy];
    [userInfo removeObjectForKey:@"guestID"];
    NSExtensionItem *item = [[NSExtensionItem alloc] init];
    item.userInfo = userInfo;

    __weak typeof(self) weakSelf = self;
    extension.requestCancellationBlock = ^(NSUUID *requestIdentifier, NSError *error) {
        [weakSelf cleanupGuest:guestID error:error];
    };
    extension.requestInterruptionBlock = ^(NSUUID *requestIdentifier) {
        [weakSelf cleanupGuest:guestID error:nil];
    };

    [extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *identifier) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (!identifier) {
                if (completion) completion(nil, MimicLauncherError(3, @"客体进程请求失败，LiveProcess 没有响应"));
                return;
            }
            pid_t pid = 0;
            @try { pid = [extension pidForRequestIdentifier:identifier]; } @catch (NSException *e) {}
            if (pid <= 0) {
                if (completion) completion(nil, MimicLauncherError(4, @"无法获取客体进程 pid，启动已中止"));
                return;
            }

            MimicSceneHost *sceneHost = [[MimicSceneHost alloc] initWithPID:pid guestID:guestID];
            if (!sceneHost.isValid) {
                @try { [extension _kill:SIGKILL]; } @catch (NSException *e) {}
                if (completion) {
                    completion(nil, sceneHost.setupError
                        ?: MimicLauncherError(5, @"客体界面托管失败，启动已中止"));
                }
                return;
            }

            MimicGuestSession *session = [[MimicGuestSession alloc] init];
            session.extension = extension;
            session.requestID = identifier;
            session.sceneHost = sceneHost;
            session.pid = pid;
            strongSelf.sessions[guestID] = session;

            [strongSelf removeLifecycleObserversForExtension:extension];

            if (completion) completion(@(pid), nil);
        });
    }];
}

/// 扩展会以宿主 UIApplication 为 object 注册生命周期观察者，
/// 不摘掉的话客体场景的前后台事件会和宿主串话。
- (void)removeLifecycleObserversForExtension:(NSExtension *)extension {
    NSArray<NSNotificationName> *names = @[
        UIApplicationDidBecomeActiveNotification,
        UIApplicationWillResignActiveNotification,
        UIApplicationDidEnterBackgroundNotification,
        UIApplicationWillEnterForegroundNotification,
    ];
    for (NSNotificationName name in names) {
        [[NSNotificationCenter defaultCenter] removeObserver:extension
                                                        name:name
                                                      object:UIApplication.sharedApplication];
    }
}

- (void)cleanupGuest:(NSString *)guestID error:(NSError *)error {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self cleanupGuest:guestID error:error];
        });
        return;
    }
    MimicGuestSession *session = self.sessions[guestID];
    if (!session) return;
    [self.sessions removeObjectForKey:guestID];
    [session.sceneHost invalidate];
    if (self.onGuestTerminated) self.onGuestTerminated(guestID, error);
}

- (void)terminateGuest:(NSString *)guestID {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self terminateGuest:guestID];
        });
        return;
    }
    MimicGuestSession *session = self.sessions[guestID];
    if (!session) return;
    NSExtension *extension = session.extension;

    BOOL signalled = NO;
    @try {
        if ([extension respondsToSelector:@selector(_kill:)]) {
            [extension _kill:SIGTERM];
            signalled = YES;
        }
    } @catch (NSException *e) {}
    if (!signalled) {
        @try {
            if ([extension respondsToSelector:@selector(cancelExtensionRequestWithError:)]) {
                [extension cancelExtensionRequestWithError:
                    MimicLauncherError(6, @"用户关闭客体")];
            }
        } @catch (NSException *e) {}
    }

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        MimicGuestSession *still = strongSelf.sessions[guestID];
        if (still) {
            @try { [still.extension _kill:SIGKILL]; } @catch (NSException *e) {}
        }
    });
    // 兜底：信号都发了会话还赖着不走，就强制清理，避免界面残留。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf cleanupGuest:guestID error:nil];
    });
}

- (UIViewController *)hostViewControllerForGuest:(NSString *)guestID {
    return self.sessions[guestID].sceneHost.viewController;
}

- (void)setGuest:(NSString *)guestID foreground:(BOOL)foreground {
    [self.sessions[guestID].sceneHost setForeground:foreground];
}

@end
