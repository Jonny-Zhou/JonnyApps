/*
 * MimicStore — LiveProcess guest engine
 * Copyright (C) 2026 Jonny
 *
 * MimicStore is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * MimicStore is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with MimicStore.  If not, see <https://www.gnu.org/licenses/>.
 */

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <stdlib.h>

#import "MimicBootstrap.h"
#import "MimicRebind.h"

// ---------------------------------------------------------------------------
// NSExtension 请求处理: 接收宿主传来的 appInfo
// ---------------------------------------------------------------------------

@interface MimicProcessHandler : NSObject <NSExtensionRequestHandling>
+ (NSDictionary *)appInfo;
+ (NSExtensionContext *)extensionContext;
@end

static NSExtensionContext *sExtensionContext = nil;
static NSDictionary *sAppInfo = nil;
static NSMutableArray<NSURL *> *sBookmarkedURLs = nil;

@implementation MimicProcessHandler

+ (NSDictionary *)appInfo {
    return sAppInfo;
}

+ (NSExtensionContext *)extensionContext {
    return sExtensionContext;
}

- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
    sExtensionContext = context;
    NSExtensionItem *item = context.inputItems.firstObject;
    sAppInfo = item.userInfo;
    NSLog(@"[Mimic] 收到启动请求: %@", sAppInfo[@"guestBID"] ?: @"(unknown)");
    // 把控制权交还给 MimicProcessMain
    CFRunLoopStop(CFRunLoopGetMain());
}

@end

// ---------------------------------------------------------------------------
// 扩展主流程
// ---------------------------------------------------------------------------

static int MimicProcessMain(int argc, char *argv[]) {
    // 等 NSExtensionContext 完成初始化并投递 appInfo;
    // beginRequestWithExtensionContext: 会停掉这个 runloop。
    CFRunLoopRun();

    NSDictionary *appInfo = [MimicProcessHandler appInfo];
    if (!appInfo) {
        NSLog(@"[Mimic] 未收到 appInfo, 退出");
        return 1;
    }

    // 保存扩展自身的 HOME, bootstrap 覆写 HOME 前先留档
    const char *home = getenv("HOME");
    if (home) {
        setenv("LP_HOME_PATH", home, 1);
    }

    // 解析安全作用域 bookmark, 保持访问权限与 URL 对象常驻
    sBookmarkedURLs = [NSMutableArray array];
    NSArray *bookmarks = appInfo[@"bookmarks"];
    if ([bookmarks isKindOfClass:[NSArray class]]) {
        for (id entry in bookmarks) {
            if (![entry isKindOfClass:[NSData class]]) {
                continue;
            }
            BOOL isStale = NO;
            NSError *error = nil;
            NSURL *url = [NSURL URLByResolvingBookmarkData:entry
                                                   options:0
                                             relativeToURL:nil
                                       bookmarkDataIsStale:&isStale
                                                     error:&error];
            if (!url) {
                NSLog(@"[Mimic] bookmark 解析失败: %@", error);
                continue;
            }
            if (![url startAccessingSecurityScopedResource]) {
                NSLog(@"[Mimic] startAccessingSecurityScopedResource 失败: %@", url);
            }
            [sBookmarkedURLs addObject:url];
        }
    }

    return MimicBootstrapMain(argc, argv, appInfo);
}

// ---------------------------------------------------------------------------
// 入口覆写
// ---------------------------------------------------------------------------

// NSExtensionMain 会 dlopen UIKit 后调用 UIApplicationMain;
// dyld API 钩子吞掉那次 dlopen 并返回 RTLD_MAIN_ONLY,
// 于是它在这里找到本进程导出的假 UIApplicationMain。
__attribute__((visibility("default")))
int UIApplicationMain(int argc, char *argv[], NSString *principalClassName, NSString *delegateClassName) {
    (void)principalClassName;
    (void)delegateClassName;
    return MimicProcessMain(argc, argv);
}

__attribute__((visibility("default")))
int NSExtensionMain(int argc, char *argv[]) {
    MimicInstallDyldDlopenHook();
    int (*realMain)(int, char **) = (int (*)(int, char **))dlsym(RTLD_NEXT, "NSExtensionMain");
    if (!realMain) {
        NSLog(@"[Mimic] 找不到真实的 NSExtensionMain");
        return 1;
    }
    return realMain(argc, argv);
}
