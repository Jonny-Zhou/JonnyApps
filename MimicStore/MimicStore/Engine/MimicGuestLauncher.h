//
//  MimicGuestLauncher.h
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
//  宿主侧客体启动器：经 NSExtension 拉起 LiveProcess 扩展进程，
//  把客体信息（路径、书签、模块等）经 extension item 的 userInfo 传过去，
//  再由 MimicSceneHost 把客体界面托管回宿主窗口。原始实现。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface MimicGuestLauncher : NSObject

+ (instancetype)shared;

/// 客体进程终止（自然退出、被系统杀、或主动关闭）时回调，guestID 为 UUID 字符串。
@property (nonatomic, copy, nullable) void (^onGuestTerminated)(NSString *guestID, NSError *_Nullable error);

/// 启动客体。info 必须包含 guestID（UUID 字符串）；其余键原样经 userInfo 传给扩展：
/// guestBundlePath / containerPath / hostHomePath / guestBID / guestName /
/// bookmarks（NSArray<NSData*>）/ tweakPaths（NSArray<NSString*>）/
/// appGroupID / appGroupPath / hostBID。
/// completion 在主队列回调，成功时 pid 非空。已运行的客体直接回调现有 pid。
- (void)launchGuestWithInfo:(NSDictionary *)info
                 completion:(void (^)(NSNumber *_Nullable pid, NSError *_Nullable error))completion
    NS_SWIFT_NAME(launchGuest(withInfo:completion:));

/// 关闭客体：先 SIGTERM，3 秒后仍存活则 SIGKILL。
- (void)terminateGuest:(NSString *)guestID
    NS_SWIFT_NAME(terminateGuest(_:));

/// 客体界面所在的视图控制器，未运行时返回 nil。
- (UIViewController *_Nullable)hostViewControllerForGuest:(NSString *)guestID
    NS_SWIFT_NAME(hostViewController(forGuest:));

/// 前台/后台切换（不杀进程）。
- (void)setGuest:(NSString *)guestID foreground:(BOOL)foreground
    NS_SWIFT_NAME(setGuest(_:foreground:));

@end

NS_ASSUME_NONNULL_END
