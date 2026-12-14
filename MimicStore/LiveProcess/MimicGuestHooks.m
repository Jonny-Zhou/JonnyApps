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

#import "MimicGuestHooks.h"
#import "MimicBootstrap.h"
#import "MimicRebind.h"

#import <CoreFoundation/CFPreferences.h>
#import <Security/Security.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <string.h>

static NSString *sContainerPath = nil;
static NSString *sGuestBID = nil;
static NSString *sAppGroupPath = nil;
static BOOL sHooksInstalled = NO;

@interface NSUserDefaults (MimicPrivate)
- (void)_setIdentifier:(NSString *)identifier;
@end

// ---------------------------------------------------------------------------
// UserDefaults 隔离: CFPrefsPlistSource
// ---------------------------------------------------------------------------

// 供体类: 方法先加到 CFPrefsPlistSource 上再与原方法交换实现。
// objc_method_family(init) 让 ARC 按 init 家族处理返回值的所有权,
// 与被交换的原始 init 保持平衡。
@interface MimicPrefsDonor : NSObject
- (id)mimic_initWithDomain:(id)domain
                      user:(id)user
                    byHost:(BOOL)byHost
             containerPath:(id)containerPath
    containingPreferences:(id)prefs __attribute__((objc_method_family(init)));
@end

@implementation MimicPrefsDonor

- (id)mimic_initWithDomain:(id)domain
                      user:(id)user
                    byHost:(BOOL)byHost
             containerPath:(id)containerPath
    containingPreferences:(id)prefs {
    NSString *domainString = [domain isKindOfClass:[NSString class]] ? domain : nil;

    BOOL isAppleDomain = domainString &&
        ([domainString hasPrefix:@"com.apple."] ||
         [domainString hasPrefix:@"group.com.apple."] ||
         [domainString hasPrefix:@"systemgroup.com.apple."]);

    // 宿主自己的 app group 偏好必须落回真实 group 容器,
    // 否则宿主读不到我们写入的启动错误等信息。
    NSString *hostGroupID = MimicAppGroupID();
    BOOL isHostGroup = domainString && hostGroupID && [domainString isEqualToString:hostGroupID];
    if (!isHostGroup && sAppGroupPath && [containerPath isKindOfClass:[NSString class]] &&
        [(NSString *)containerPath hasPrefix:sAppGroupPath]) {
        isHostGroup = YES;
    }

    if (!isAppleDomain && !isHostGroup) {
        containerPath = sContainerPath;
        if (user && CFEqual((__bridge CFTypeRef)user, kCFPreferencesAnyUser)) {
            user = (__bridge id)kCFPreferencesCurrentUser;
        }
    }
    return [self mimic_initWithDomain:domain
                                 user:user
                               byHost:byHost
                        containerPath:containerPath
               containingPreferences:prefs];
}

@end

static void MimicInstallPrefsHook(void) {
    Class prefsClass = NSClassFromString(@"CFPrefsPlistSource");
    if (!prefsClass) {
        NSLog(@"[Mimic] 找不到 CFPrefsPlistSource, 跳过偏好隔离");
        return;
    }
    SEL originalSelector = @selector(initWithDomain:user:byHost:containerPath:containingPreferences:);
    SEL hookSelector = @selector(mimic_initWithDomain:user:byHost:containerPath:containingPreferences:);
    Method originalMethod = class_getInstanceMethod(prefsClass, originalSelector);
    if (!originalMethod) {
        NSLog(@"[Mimic] CFPrefsPlistSource 缺少目标 init, 跳过偏好隔离");
        return;
    }
    Method donorMethod = class_getInstanceMethod([MimicPrefsDonor class], hookSelector);
    class_addMethod(prefsClass, hookSelector,
                    method_getImplementation(donorMethod), method_getTypeEncoding(donorMethod));
    method_exchangeImplementations(originalMethod, class_getInstanceMethod(prefsClass, hookSelector));
    NSLog(@"[Mimic] CFPrefsPlistSource 隔离钩子已安装");
}

// ---------------------------------------------------------------------------
// UserDefaults 隔离: standardUserDefaults
// ---------------------------------------------------------------------------

static NSUserDefaults *sGuestDefaults = nil;

static void MimicInstallStandardDefaults(void) {
    if (!sGuestBID) {
        NSLog(@"[Mimic] guestBID 为空, 跳过 standardUserDefaults 替换");
        return;
    }
    NSString *prefsDirectory = [sContainerPath stringByAppendingPathComponent:@"Library/Preferences"];
    [[NSFileManager defaultManager] createDirectoryAtPath:prefsDirectory
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];

    sGuestDefaults = [[NSUserDefaults alloc] initWithSuiteName:sGuestBID];
    [sGuestDefaults _setIdentifier:sGuestBID];

    Method method = class_getClassMethod([NSUserDefaults class], @selector(standardUserDefaults));
    method_setImplementation(method, imp_implementationWithBlock(^NSUserDefaults *(id self) {
        return sGuestDefaults;
    }));
    NSLog(@"[Mimic] standardUserDefaults 已替换为 guest defaults (%@)", sGuestBID);
}

// ---------------------------------------------------------------------------
// app group 容器重定向
// ---------------------------------------------------------------------------

@interface NSFileManager (MimicHooks)
- (NSURL *)mimic_containerURLForSecurityApplicationGroupIdentifier:(NSString *)identifier;
@end

@implementation NSFileManager (MimicHooks)

- (NSURL *)mimic_containerURLForSecurityApplicationGroupIdentifier:(NSString *)identifier {
    NSString *hostGroupID = MimicAppGroupID();
    if (!identifier || (hostGroupID && [identifier isEqualToString:hostGroupID])) {
        return [self mimic_containerURLForSecurityApplicationGroupIdentifier:identifier];
    }
    // guest 的 group 容器映射到其容器内的 AppGroup/<identifier>
    NSString *groupPath = [[sContainerPath stringByAppendingPathComponent:@"AppGroup"]
        stringByAppendingPathComponent:identifier];
    NSString *cachesPath = [groupPath stringByAppendingPathComponent:@"Library/Caches"];
    [[NSFileManager defaultManager] createDirectoryAtPath:cachesPath
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return [NSURL fileURLWithPath:groupPath isDirectory:YES];
}

@end

static void MimicInstallFileManagerHook(void) {
    Method original = class_getInstanceMethod([NSFileManager class],
                                              @selector(containerURLForSecurityApplicationGroupIdentifier:));
    Method hook = class_getInstanceMethod([NSFileManager class],
                                          @selector(mimic_containerURLForSecurityApplicationGroupIdentifier:));
    if (original && hook) {
        method_exchangeImplementations(original, hook);
        NSLog(@"[Mimic] app group 容器重定向已安装");
    }
}

// ---------------------------------------------------------------------------
// 钥匙串隔离
// ---------------------------------------------------------------------------

// Security 框架 SPI: 读取自身 entitlements
typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

static NSString *sKeychainBucketGroup = nil;
static OSStatus (*sOrigSecItemAdd)(CFDictionaryRef, CFTypeRef *) = NULL;
static OSStatus (*sOrigSecItemCopyMatching)(CFDictionaryRef, CFTypeRef *) = NULL;
static OSStatus (*sOrigSecItemUpdate)(CFDictionaryRef, CFDictionaryRef) = NULL;
static OSStatus (*sOrigSecItemDelete)(CFDictionaryRef) = NULL;

static NSString *MimicTeamPrefix(void) {
    SecTaskRef task = SecTaskCreateFromSelf(NULL);
    if (!task) {
        return nil;
    }
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, CFSTR("application-identifier"), NULL);
    CFRelease(task);
    if (!value) {
        return nil;
    }
    NSString *applicationIdentifier = (__bridge_transfer NSString *)value;
    NSRange dot = [applicationIdentifier rangeOfString:@"."];
    if (dot.location == NSNotFound) {
        return nil;
    }
    return [applicationIdentifier substringToIndex:dot.location + 1];
}

// FNV-1a: 跨启动稳定的哈希, 决定 guest 落入哪个钥匙串桶
static uint32_t MimicStableHash(NSString *string) {
    const uint8_t *bytes = (const uint8_t *)string.UTF8String;
    uint32_t hash = 2166136261u;
    while (bytes && *bytes) {
        hash ^= *bytes++;
        hash *= 16777619u;
    }
    return hash;
}

// 把查询/属性字典的 access group 改写到 guest 的桶组。
// 无需改写时返回 NULL, 调用方直接用原字典。
static CFDictionaryRef MimicRewriteKeychainQuery(CFDictionaryRef query) {
    if (!query || !sKeychainBucketGroup) {
        return NULL;
    }
    NSDictionary *dict = (__bridge NSDictionary *)query;
    NSString *classKey = (__bridge NSString *)kSecClass;
    NSString *groupKey = (__bridge NSString *)kSecAttrAccessGroup;

    BOOL hasGroup = dict[groupKey] != nil;
    id secClass = dict[classKey];
    BOOL classEligible = NO;
    if (secClass) {
        classEligible = [secClass isEqual:(__bridge NSString *)kSecClassGenericPassword] ||
                        [secClass isEqual:(__bridge NSString *)kSecClassInternetPassword] ||
                        [secClass isEqual:(__bridge NSString *)kSecClassCertificate] ||
                        [secClass isEqual:(__bridge NSString *)kSecClassKey] ||
                        [secClass isEqual:(__bridge NSString *)kSecClassIdentity];
    }
    // 已有 group 的一律改桶 (含 guest 原 team 的 group);
    // 没有 group 时仅对可隔离的 class 补桶组。
    if (!hasGroup && !classEligible) {
        return NULL;
    }
    NSMutableDictionary *mutable = [dict mutableCopy];
    mutable[groupKey] = sKeychainBucketGroup;
    return (__bridge_retained CFDictionaryRef)mutable;
}

static OSStatus MimicSecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    CFDictionaryRef rewritten = MimicRewriteKeychainQuery(attributes);
    OSStatus status = sOrigSecItemAdd(rewritten ?: attributes, result);
    if (rewritten) CFRelease(rewritten);
    return status;
}

static OSStatus MimicSecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    CFDictionaryRef rewritten = MimicRewriteKeychainQuery(query);
    OSStatus status = sOrigSecItemCopyMatching(rewritten ?: query, result);
    if (rewritten) CFRelease(rewritten);
    return status;
}

static OSStatus MimicSecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    CFDictionaryRef rewrittenQuery = MimicRewriteKeychainQuery(query);
    CFDictionaryRef rewrittenAttributes = MimicRewriteKeychainQuery(attributesToUpdate);
    OSStatus status = sOrigSecItemUpdate(rewrittenQuery ?: query,
                                         rewrittenAttributes ?: attributesToUpdate);
    if (rewrittenQuery) CFRelease(rewrittenQuery);
    if (rewrittenAttributes) CFRelease(rewrittenAttributes);
    return status;
}

static OSStatus MimicSecItemDelete(CFDictionaryRef query) {
    CFDictionaryRef rewritten = MimicRewriteKeychainQuery(query);
    OSStatus status = sOrigSecItemDelete(rewritten ?: query);
    if (rewritten) CFRelease(rewritten);
    return status;
}

static void MimicInstallKeychainHooks(void) {
    NSString *teamPrefix = MimicTeamPrefix();
    if (!teamPrefix) {
        NSLog(@"[Mimic] 读不到 team 前缀, 跳过钥匙串隔离");
        return;
    }
    NSUInteger bucket = MimicStableHash(sGuestBID ?: @"") % 16;
    sKeychainBucketGroup = [NSString stringWithFormat:@"%@com.jonny.mimicstore.shared.%lu",
                                                      teamPrefix, (unsigned long)bucket];

    MimicRebindSymbol("SecItemAdd", (void *)MimicSecItemAdd, (void **)&sOrigSecItemAdd);
    MimicRebindSymbol("SecItemCopyMatching", (void *)MimicSecItemCopyMatching,
                      (void **)&sOrigSecItemCopyMatching);
    MimicRebindSymbol("SecItemUpdate", (void *)MimicSecItemUpdate, (void **)&sOrigSecItemUpdate);
    MimicRebindSymbol("SecItemDelete", (void *)MimicSecItemDelete, (void **)&sOrigSecItemDelete);

    // dlsym 解析失败时的兜底: 直接取 Security 框架的函数地址
    if (!sOrigSecItemAdd) sOrigSecItemAdd = SecItemAdd;
    if (!sOrigSecItemCopyMatching) sOrigSecItemCopyMatching = SecItemCopyMatching;
    if (!sOrigSecItemUpdate) sOrigSecItemUpdate = SecItemUpdate;
    if (!sOrigSecItemDelete) sOrigSecItemDelete = SecItemDelete;

    NSLog(@"[Mimic] 钥匙串隔离组: %@", sKeychainBucketGroup);
}

// ---------------------------------------------------------------------------
// IDFV 隔离
// ---------------------------------------------------------------------------

static NSUUID *sGuestIDFV = nil;
static BOOL sIDFVSwizzled = NO;

@interface MimicIDFVDonor : NSObject
- (NSUUID *)mimic_identifierForVendor;
@end

@implementation MimicIDFVDonor
- (NSUUID *)mimic_identifierForVendor {
    return sGuestIDFV;
}
@end

static NSUUID *MimicLoadOrCreateIDFV(void) {
    NSString *path = [sContainerPath stringByAppendingPathComponent:@"Library/.mimic-idfv"];
    NSString *existing = [NSString stringWithContentsOfFile:path
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
    if (existing) {
        NSString *trimmed = [existing stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:trimmed];
        if (uuid) {
            return uuid;
        }
    }
    NSUUID *uuid = [NSUUID UUID];
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    [uuid.UUIDString writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return uuid;
}

// UIDevice 要等 UIKit 加载后才存在; 没找到时靠 add-image 回调重试,
// guest 的 +load/main 都在 dlopen 返回之后, 时机足够。
static void MimicTrySwizzleIDFV(void) {
    if (sIDFVSwizzled) {
        return;
    }
    Class deviceClass = NSClassFromString(@"UIDevice");
    if (!deviceClass) {
        return;
    }
    Method original = class_getInstanceMethod(deviceClass, @selector(identifierForVendor));
    if (!original) {
        return;
    }
    if (!sGuestIDFV) {
        sGuestIDFV = MimicLoadOrCreateIDFV();
    }
    Method donor = class_getInstanceMethod([MimicIDFVDonor class], @selector(mimic_identifierForVendor));
    class_addMethod(deviceClass, @selector(mimic_identifierForVendor),
                    method_getImplementation(donor), method_getTypeEncoding(original));
    method_exchangeImplementations(original,
                                   class_getInstanceMethod(deviceClass, @selector(mimic_identifierForVendor)));
    sIDFVSwizzled = YES;
    NSLog(@"[Mimic] IDFV 已隔离: %@", sGuestIDFV);
}

static void MimicHooksAddImageCallback(const struct mach_header *mh, intptr_t slide) {
    (void)mh;
    (void)slide;
    MimicTrySwizzleIDFV();
}

// ---------------------------------------------------------------------------
// dlopen 路径重写
// ---------------------------------------------------------------------------

static void *(*sOrigDlopen)(const char *, int) = NULL;

static void *MimicDlopen(const char *path, int mode) {
    if (!sOrigDlopen) {
        sOrigDlopen = (void *(*)(const char *, int))dlsym(RTLD_DEFAULT, "dlopen");
        if (!sOrigDlopen) {
            return NULL;
        }
    }
    if (path) {
        const char *prefix = "@executable_path/";
        size_t prefixLength = strlen(prefix);
        NSString *remainder = nil;
        if (strncmp(path, prefix, prefixLength) == 0) {
            remainder = @(path + prefixLength);
        } else if (strcmp(path, "@executable_path") == 0) {
            remainder = @"";
        }
        // @loader_path 由 dyld 按调用方镜像解析, 本就正确, 不动
        if (remainder) {
            NSString *bundlePath = MimicGuestBundle().bundlePath;
            if (bundlePath) {
                NSString *candidate = remainder.length
                    ? [bundlePath stringByAppendingPathComponent:remainder]
                    : bundlePath;
                if ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
                    return sOrigDlopen(candidate.UTF8String, mode);
                }
                NSLog(@"[Mimic] dlopen 重写目标不存在, 回退原路径: %@", candidate);
            }
        }
    }
    return sOrigDlopen(path, mode);
}

// ---------------------------------------------------------------------------
// 安装入口
// ---------------------------------------------------------------------------

void MimicGuestHooksInit(NSString *containerPath, NSString *guestBID, NSString *appGroupPath) {
    if (sHooksInstalled) {
        return;
    }
    sHooksInstalled = YES;
    sContainerPath = containerPath;
    sGuestBID = guestBID;
    sAppGroupPath = appGroupPath;

    MimicInstallPrefsHook();          // 先装 prefs 钩子, guest defaults 的源才落对容器
    MimicInstallStandardDefaults();
    MimicInstallFileManagerHook();
    MimicInstallKeychainHooks();

    MimicTrySwizzleIDFV();
    _dyld_register_func_for_add_image(MimicHooksAddImageCallback);

    MimicRebindSymbol("dlopen", (void *)MimicDlopen, (void **)&sOrigDlopen);
    if (!sOrigDlopen) {
        sOrigDlopen = (void *(*)(const char *, int))dlsym(RTLD_DEFAULT, "dlopen");
    }

    NSLog(@"[Mimic] guest 钩子安装完成");
}
