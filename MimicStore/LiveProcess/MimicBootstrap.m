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

#import "MimicBootstrap.h"
#import "MimicGuestHooks.h"
#import "MimicRebind.h"

#import <crt_externs.h>
#import <dlfcn.h>
#import <limits.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

#ifndef RTLD_FIRST
#define RTLD_FIRST 0x100
#endif

// CoreFoundation 私有 SPI: 进程路径与程序名的可写全局指针
extern const char **_CFGetProcessPath(void);
extern const char **_CFGetProgname(void);

@interface NSBundle (MimicPrivate)
@property (nonatomic, readonly) CFBundleRef _cfBundle;
@end

@interface NSProcessInfo (MimicPrivate)
- (void)setArguments:(NSArray<NSString *> *)arguments;
@end

static NSBundle *sHostBundle = nil;
static NSBundle *sGuestBundle = nil;
static NSDictionary *sAppInfo = nil;
static NSString *sGuestBID = nil;
static NSString *sGuestBundlePath = nil;
static NSString *sContainerPath = nil;
static NSString *sAppGroupPath = nil;
static NSString *sAppGroupID = nil;
static NSString *sHostBID = nil;

NSBundle *MimicHostBundle(void) { return sHostBundle; }
NSBundle *MimicGuestBundle(void) { return sGuestBundle; }
NSDictionary *MimicAppInfo(void) { return sAppInfo; }
NSString *MimicGuestBundleID(void) { return sGuestBID; }
NSString *MimicGuestBundlePath(void) { return sGuestBundlePath; }
NSString *MimicContainerPath(void) { return sContainerPath; }
NSString *MimicAppGroupPath(void) { return sAppGroupPath; }
NSString *MimicAppGroupID(void) { return sAppGroupID; }
NSString *MimicHostBundleID(void) { return sHostBID; }

// ---------------------------------------------------------------------------
// 覆写 +[NSBundle mainBundle]
// ---------------------------------------------------------------------------

// +[NSBundle mainBundle] 的实现里有一对 adrp+add 计算出 Foundation 的
// _MergedGlobals 地址, 其中某个槽位缓存着 mainBundle 单例。
// 找到 adrp+add、定位旧单例槽位、换成 guest bundle 即可。
static BOOL MimicOverwriteMainNSBundle(NSBundle *guestBundle) {
    NSBundle *oldMain = [NSBundle mainBundle];
    NSString *oldPath = oldMain.executablePath;

    Method method = class_getClassMethod([NSBundle class], @selector(mainBundle));
    uint32_t *impl = (uint32_t *)method_getImplementation(method);
    BOOL replaced = NO;

    for (int i = 0; i < 20 && !replaced; i++) {
        uint64_t mergedGlobals = MimicEmulateADRPAdd(impl[i], impl[i + 1], (uint64_t)&impl[i]);
        if (!mergedGlobals) {
            continue;
        }
        // iOS 17 上 adrp+add 得到的是 _MergedGlobals+4, 随后用 ldur 读取;
        // 检测到 ldur 时把基址减 4 还原。
        if ((impl[i + 4] & 0xFF000000) == 0xF8000000) {
            mergedGlobals -= 4;
        }
        void **globals = (void **)mergedGlobals;
        for (int slot = 0; slot < 20; slot++) {
            if (globals[slot] == (__bridge void *)oldMain) {
                MimicWritePointer(&globals[slot], (__bridge void *)guestBundle);
                replaced = YES;
                break;
            }
        }
    }

    NSString *newPath = [NSBundle mainBundle].executablePath;
    BOOL ok = replaced && newPath && ![newPath isEqualToString:oldPath];
    NSLog(@"[Mimic] NSBundle.mainBundle 覆写%@: %@ -> %@", ok ? @"成功" : @"失败", oldPath, newPath);
    return ok;
}

// ---------------------------------------------------------------------------
// 覆写 CFBundleGetMainBundle
// ---------------------------------------------------------------------------

// iOS 27+: __mainBundle 的加载紧跟在第一条 tbz 之后,
// 地址 = adrp(pc-1) + ldr(pc+1)。
static void **MimicFindMainCFBundleSlotTBZ(uint32_t *pc) {
    for (int i = 1; i < 256; i++) {
        if ((pc[i] & 0x7F000000) == 0x36000000) {
            uint64_t address = MimicEmulateADRPLdr(pc[i - 1], pc[i + 1], (uint64_t)&pc[i - 1]);
            if (address) {
                return (void **)address;
            }
        }
    }
    return NULL;
}

// iOS 26 及以前: tbnz 跳到加载 __mainBundle 的 ldr,
// 地址 = adrp(pc-1) + ldr(跳转目标)。
static void **MimicFindMainCFBundleSlotTBNZ(uint32_t *pc) {
    for (int i = 1; i < 256; i++) {
        uint64_t target = MimicTBNZJumpAddress(pc[i], (uint64_t)&pc[i]);
        if (!target) {
            continue;
        }
        uint64_t address = MimicEmulateADRPLdr(pc[i - 1], *(uint32_t *)target, (uint64_t)&pc[i - 1]);
        if (address) {
            return (void **)address;
        }
    }
    return NULL;
}

static BOOL MimicOverwriteMainCFBundle(NSBundle *guestBundle) {
    uint32_t *pc = (uint32_t *)(void *)CFBundleGetMainBundle;
    NSInteger majorVersion = [NSProcessInfo processInfo].operatingSystemVersion.majorVersion;

    void **slot = (majorVersion >= 27) ? MimicFindMainCFBundleSlotTBZ(pc)
                                       : MimicFindMainCFBundleSlotTBNZ(pc);
    if (!slot) {
        slot = (majorVersion >= 27) ? MimicFindMainCFBundleSlotTBNZ(pc)
                                    : MimicFindMainCFBundleSlotTBZ(pc);
    }
    if (!slot) {
        NSLog(@"[Mimic] 找不到 __mainBundle 全局槽位");
        return NO;
    }

    CFBundleRef guestCFBundle = guestBundle._cfBundle;
    MimicWritePointer(slot, (void *)guestCFBundle);
    BOOL ok = (CFBundleGetMainBundle() == guestCFBundle);
    NSLog(@"[Mimic] CFBundleGetMainBundle 覆写%@", ok ? @"成功" : @"失败");
    return ok;
}

// ---------------------------------------------------------------------------
// 进程身份
// ---------------------------------------------------------------------------

static BOOL sSwiftProcessInfoHandled = NO;

// Swift 的 ProcessInfo 背后是 _NSSwiftProcessInfo, 它可能自带一份
// 启动时缓存的 arguments。把它自己的 -arguments 实现换成 NSProcessInfo
// 的, 使其读到我们改写后的参数。该类要等 Swift 运行时加载后才存在,
// 因此没找到时注册 add-image 回调重试。
static void MimicRedirectSwiftProcessInfo(void) {
    if (sSwiftProcessInfoHandled) {
        return;
    }
    Class swiftClass = NSClassFromString(@"_NSSwiftProcessInfo");
    if (!swiftClass) {
        return;
    }
    unsigned int methodCount = 0;
    Method *methods = class_copyMethodList(swiftClass, &methodCount);
    BOOL definesArguments = NO;
    for (unsigned int i = 0; i < methodCount; i++) {
        if (method_getName(methods[i]) == @selector(arguments)) {
            definesArguments = YES;
            break;
        }
    }
    free(methods);

    if (definesArguments) {
        Method nsMethod = class_getInstanceMethod([NSProcessInfo class], @selector(arguments));
        Method swiftMethod = class_getInstanceMethod(swiftClass, @selector(arguments));
        method_setImplementation(swiftMethod, method_getImplementation(nsMethod));
        NSLog(@"[Mimic] _NSSwiftProcessInfo.arguments 已重定向到 NSProcessInfo");
    }
    sSwiftProcessInfoHandled = YES;
}

static void MimicBootstrapAddImageCallback(const struct mach_header *mh, intptr_t slide) {
    (void)mh;
    (void)slide;
    MimicRedirectSwiftProcessInfo();
}

static void MimicSetupProcessIdentity(NSString *execPath, NSBundle *guestBundle) {
    NSProcessInfo *processInfo = [NSProcessInfo processInfo];

    NSMutableArray<NSString *> *arguments = [NSMutableArray arrayWithObject:execPath];
    NSArray<NSString *> *oldArguments = processInfo.arguments;
    if (oldArguments.count > 1) {
        [arguments addObjectsFromArray:[oldArguments subarrayWithRange:NSMakeRange(1, oldArguments.count - 1)]];
    }
    [processInfo setArguments:arguments];

    NSString *processName = guestBundle.infoDictionary[@"CFBundleExecutable"] ?: execPath.lastPathComponent;
    processInfo.processName = processName;
    *_CFGetProgname() = strdup(processName.UTF8String);

    MimicRedirectSwiftProcessInfo();
    if (!sSwiftProcessInfoHandled) {
        _dyld_register_func_for_add_image(MimicBootstrapAddImageCallback);
    }
}

// ---------------------------------------------------------------------------
// guest 入口查找
// ---------------------------------------------------------------------------

typedef int (*MimicMainFunction)(int argc, char **argv, char **envp);

static void *MimicFindGuestEntryPoint(NSString *execPath) {
    const char *target = execPath.UTF8String;
    char targetReal[PATH_MAX];
    BOOL hasTargetReal = realpath(target, targetReal) != NULL;

    const struct mach_header_64 *header = NULL;
    uint32_t imageCount = _dyld_image_count();
    for (uint32_t i = 0; i < imageCount; i++) {
        const char *imageName = _dyld_get_image_name(i);
        if (!imageName) {
            continue;
        }
        BOOL match = strcmp(imageName, target) == 0;
        if (!match && hasTargetReal) {
            char imageReal[PATH_MAX];
            if (realpath(imageName, imageReal)) {
                match = strcmp(imageReal, targetReal) == 0;
            }
        }
        if (match) {
            header = (const struct mach_header_64 *)_dyld_get_image_header(i);
            break;
        }
    }
    if (!header || header->magic != MH_MAGIC_64) {
        NSLog(@"[Mimic] 在 dyld 镜像列表中找不到 guest 可执行文件: %@", execPath);
        return NULL;
    }

    const uint8_t *commandCursor = (const uint8_t *)header + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *command = (const struct load_command *)commandCursor;
        if (command->cmd == LC_MAIN) {
            uint32_t entryoff = ((const struct entry_point_command *)command)->entryoff;
            return (void *)((const uint8_t *)header + entryoff);
        }
        if (command->cmdsize == 0) {
            break;
        }
        commandCursor += command->cmdsize;
    }
    NSLog(@"[Mimic] guest 可执行文件没有 LC_MAIN: %@", execPath);
    return NULL;
}

// ---------------------------------------------------------------------------
// 启动主流程
// ---------------------------------------------------------------------------

typedef void *(*MimicDlopenFunction)(const char *path, int mode);

static MimicDlopenFunction MimicRealDlopen(void) {
    static MimicDlopenFunction function = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        function = (MimicDlopenFunction)dlsym(RTLD_DEFAULT, "dlopen_nolock");
        if (!function) {
            function = (MimicDlopenFunction)dlsym(RTLD_DEFAULT, "dlopen");
        }
    });
    return function;
}

static void MimicReportLaunchError(NSString *errorString) {
    NSLog(@"[Mimic] guest 启动失败: %@", errorString);
    NSUserDefaults *defaults = sAppGroupID
        ? [[NSUserDefaults alloc] initWithSuiteName:sAppGroupID]
        : [NSUserDefaults standardUserDefaults];
    [defaults setObject:errorString forKey:@"MimicLastLaunchError"];
    [defaults synchronize];
}

static void MimicNoopSetUncaughtExceptionHandler(NSUncaughtExceptionHandler *handler) {
    (void)handler;
    // guest 不得改动扩展进程的未捕获异常处理
}

int MimicBootstrapMain(int argc, char *argv[], NSDictionary *appInfo) {
    @autoreleasepool {
        sAppInfo = appInfo;
        sHostBundle = [NSBundle mainBundle];
        sGuestBundlePath = appInfo[@"guestBundlePath"];
        sContainerPath = appInfo[@"containerPath"];
        sGuestBID = appInfo[@"guestBID"];
        sAppGroupPath = appInfo[@"appGroupPath"];
        sAppGroupID = appInfo[@"appGroupID"];
        sHostBID = appInfo[@"hostBID"];
        NSString *hostHomePath = appInfo[@"hostHomePath"];
        if (!hostHomePath) {
            const char *lpHome = getenv("LP_HOME_PATH");
            hostHomePath = lpHome ? @(lpHome) : @"";
        }

        if (!sGuestBundlePath || !sContainerPath) {
            NSLog(@"[Mimic] appInfo 缺少 guestBundlePath/containerPath: %@", appInfo);
            return 1;
        }

        NSBundle *guestBundle = [NSBundle bundleWithPath:sGuestBundlePath];
        if (!guestBundle || !guestBundle.executablePath) {
            NSLog(@"[Mimic] guest bundle 无效或没有可执行文件: %@", sGuestBundlePath);
            return 1;
        }
        sGuestBundle = guestBundle;
        if (!sGuestBID) {
            sGuestBID = guestBundle.bundleIdentifier;
        }
        NSString *execPath = guestBundle.executablePath;
        NSLog(@"[Mimic] 准备启动 guest: %@ (%@)", appInfo[@"guestName"] ?: sGuestBID, execPath);

        // guest 容器目录 (tmp 必须是真实目录而非符号链接)
        NSFileManager *fileManager = [NSFileManager defaultManager];
        NSArray<NSString *> *subdirectories = @[
            @"Documents",
            @"Library/Caches",
            @"Library/Cookies",
            @"Library/Preferences",
            @"SystemData",
            @"tmp",
        ];
        for (NSString *subdirectory in subdirectories) {
            [fileManager createDirectoryAtPath:[sContainerPath stringByAppendingPathComponent:subdirectory]
                   withIntermediateDirectories:YES
                                    attributes:nil
                                         error:nil];
        }

        // 环境: 把 HOME 指向 guest 容器
        setenv("HOME", sContainerPath.UTF8String, 1);
        setenv("CFFIXED_USER_HOME", sContainerPath.UTF8String, 1);
        setenv("TMPDIR", [sContainerPath stringByAppendingString:@"/tmp/"].UTF8String, 1);
        setenv("MIMIC_HOME_PATH", hostHomePath.UTF8String, 1);
        if (sGuestBID) {
            setenv("MIMIC_GUEST_BID", sGuestBID.UTF8String, 1);
        }

        // 身份覆写: NSBundle / CFBundle / 进程路径 / 进程名
        MimicOverwriteMainNSBundle(guestBundle);
        MimicOverwriteMainCFBundle(guestBundle);
        *_CFGetProcessPath() = strdup(execPath.UTF8String);
        MimicOverwriteExecutablePath(execPath.UTF8String);
        MimicSetupProcessIdentity(execPath, guestBundle);

        // guest 隔离钩子
        MimicGuestHooksInit(sContainerPath, sGuestBID, sAppGroupPath);

        // guest 不得替换未捕获异常处理器
        MimicRebindSymbol("NSSetUncaughtExceptionHandler",
                          (void *)MimicNoopSetUncaughtExceptionHandler, NULL);

        // 加载 guest 可执行文件
        MimicDlopenFunction realDlopen = MimicRealDlopen();
        if (!realDlopen) {
            MimicReportLaunchError(@"找不到可用的 dlopen");
            return 1;
        }
        void *guestHandle = realDlopen(execPath.UTF8String, RTLD_LAZY | RTLD_GLOBAL | RTLD_FIRST);
        if (!guestHandle) {
            const char *error = dlerror();
            MimicReportLaunchError(error ? @(error) : @"dlopen guest 失败");
            return 1;
        }

        // 加载注入的 tweak (失败只记录, 不阻断启动)
        NSArray *tweakPaths = appInfo[@"tweakPaths"];
        if ([tweakPaths isKindOfClass:[NSArray class]]) {
            for (id tweakPath in tweakPaths) {
                if (![tweakPath isKindOfClass:[NSString class]]) {
                    continue;
                }
                void *tweakHandle = realDlopen([tweakPath UTF8String], RTLD_LAZY | RTLD_GLOBAL);
                if (!tweakHandle) {
                    const char *error = dlerror();
                    NSLog(@"[Mimic] tweak 加载失败 %@: %s", tweakPath, error ?: "unknown");
                }
            }
        }

        // 跳进 guest 的 main
        void *entryPoint = MimicFindGuestEntryPoint(execPath);
        if (!entryPoint) {
            MimicReportLaunchError(@"找不到 guest 入口点 (LC_MAIN)");
            return 1;
        }
        argv[0] = strdup(execPath.UTF8String);
        MimicMainFunction guestMain = (MimicMainFunction)entryPoint;
        NSLog(@"[Mimic] 调用 guest main: %@", execPath);
        return guestMain(argc, argv, *_NSGetEnviron());
    }
}
