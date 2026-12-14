//
//  MimicSceneHost.h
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
//  把客体进程（LiveProcess 扩展）的 scene 托管进宿主窗口：
//  iOS 18+ 走 _UISceneHostingController，iOS 17 走 FBScene 手工建场景。
//  原始实现，未复制任何第三方代码。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface MimicSceneHost : NSObject

/// 场景托管是否成功建立。失败时 viewController 返回占位页，setupError 给出原因。
@property (nonatomic, readonly) BOOL isValid;
@property (nonatomic, readonly, nullable) NSError *setupError;

/// 必须在主线程调用。
- (instancetype)initWithPID:(pid_t)pid guestID:(NSString *)guestID;

/// 客体界面所在的视图控制器（宿主负责把它嵌进自己的窗口层级）。
- (UIViewController *)viewController;

/// 前台/后台切换：只改 scene 的 foreground 标记，不杀进程。
- (void)setForeground:(BOOL)foreground;

/// 客体退出时调用：失效 presenter/scene 并释放托管引用。
- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
