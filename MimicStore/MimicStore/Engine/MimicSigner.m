//
//  MimicSigner.m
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
//  签名原理：SecPKCS12Import 取身份 → 逐个 Mach-O 拷到同级临时目录 →
//  SecCodeSignerAddSignatureWithErrors 签名 → F_CHECK_LV 校验 →
//  换回原路径（新 inode，避免内核签名缓存认旧文件）。
//  SecCodeSigner / SecTask 等 SPI 全部经 dlsym 解析，不依赖私有头文件。
//

#import "MimicSigner.h"

#import <Security/Security.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>
#import <libkern/OSByteOrder.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <string.h>
#import <unistd.h>

#ifndef F_CHECK_LV
#define F_CHECK_LV 103
#endif
#ifndef F_ADDFILESIGS_RETURN
#define F_ADDFILESIGS_RETURN 97
#endif

// fcntl(F_CHECK_LV) 的参数结构（与 Darwin struct fsignatures 布局一致）。
typedef struct {
    off_t fs_file_start;
    void *fs_blob_start;
    size_t fs_blob_size;
    int fs_fsignatures_version;
    int fs_reserved;
} MimicFSignatures;

// ---- SPI 函数指针（dlsym 解析） ----

static OSStatus (*MimicSecCodeSignerCreate)(CFDictionaryRef parameters, uint32_t flags, CFTypeRef *signer) = NULL;
static OSStatus (*MimicSecCodeSignerAddSignatureWithErrors)(CFTypeRef signer, CFTypeRef code, uint32_t flags, CFErrorRef *errors) = NULL;
static OSStatus (*MimicSecStaticCodeCreateWithPathAndAttributes)(CFURLRef path, uint32_t flags, CFDictionaryRef attributes, CFTypeRef *staticCode) = NULL;
static CFStringRef MimicKSecCodeSignerIdentity = NULL;
static CFStringRef MimicKSecCodeSignerIdentifier = NULL;
static CFArrayRef (*MimicSecCertificateCopyOrganizationalUnit)(SecCertificateRef certificate) = NULL;
static CFAbsoluteTime (*MimicSecCertificateNotValidAfter)(SecCertificateRef certificate) = NULL;
static CFTypeRef (*MimicSecTaskCreateFromSelf)(CFAllocatorRef allocator) = NULL;
static CFTypeRef (*MimicSecTaskCopyValueForEntitlement)(CFTypeRef task, CFStringRef entitlement, CFErrorRef *error) = NULL;

static BOOL MimicResolveSPI(void) {
    static dispatch_once_t onceToken;
    static BOOL signerReady = NO;
    dispatch_once(&onceToken, ^{
        MimicSecCodeSignerCreate = (OSStatus (*)(CFDictionaryRef, uint32_t, CFTypeRef *))dlsym(RTLD_DEFAULT, "SecCodeSignerCreate");
        MimicSecCodeSignerAddSignatureWithErrors = (OSStatus (*)(CFTypeRef, CFTypeRef, uint32_t, CFErrorRef *))dlsym(RTLD_DEFAULT, "SecCodeSignerAddSignatureWithErrors");
        MimicSecStaticCodeCreateWithPathAndAttributes = (OSStatus (*)(CFURLRef, uint32_t, CFDictionaryRef, CFTypeRef *))dlsym(RTLD_DEFAULT, "SecStaticCodeCreateWithPathAndAttributes");
        CFStringRef *identityKey = (CFStringRef *)dlsym(RTLD_DEFAULT, "kSecCodeSignerIdentity");
        if (identityKey) MimicKSecCodeSignerIdentity = *identityKey;
        CFStringRef *identifierKey = (CFStringRef *)dlsym(RTLD_DEFAULT, "kSecCodeSignerIdentifier");
        if (identifierKey) MimicKSecCodeSignerIdentifier = *identifierKey;
        MimicSecCertificateCopyOrganizationalUnit = (CFArrayRef (*)(SecCertificateRef))dlsym(RTLD_DEFAULT, "SecCertificateCopyOrganizationalUnit");
        MimicSecCertificateNotValidAfter = (CFAbsoluteTime (*)(SecCertificateRef))dlsym(RTLD_DEFAULT, "SecCertificateNotValidAfter");
        MimicSecTaskCreateFromSelf = (CFTypeRef (*)(CFAllocatorRef))dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
        MimicSecTaskCopyValueForEntitlement = (CFTypeRef (*)(CFTypeRef, CFStringRef, CFErrorRef *))dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
        signerReady = MimicSecCodeSignerCreate && MimicSecCodeSignerAddSignatureWithErrors
            && MimicSecStaticCodeCreateWithPathAndAttributes
            && MimicKSecCodeSignerIdentity && MimicKSecCodeSignerIdentifier;
    });
    return signerReady;
}

static NSError *MimicSignerError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"MimicSigner" code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @""}];
}

@implementation MimicSigner

// MARK: - 身份导入

/// 从 P12 数据导入签名身份。成功时 *outItems 需由调用方 CFRelease，
/// 身份对象由 items 持有，在 items 释放前有效。
+ (BOOL)importIdentityFromData:(NSData *)data
                      password:(NSString *)password
                      identity:(SecIdentityRef *)outIdentity
                         items:(CFArrayRef *)outItems
                         error:(NSError **)error {
    if (data.length == 0) {
        if (error) *error = MimicSignerError(-20, @"证书数据为空");
        return NO;
    }
    NSDictionary *options = @{(__bridge id)kSecImportExportPassphrase: password ?: @""};
    CFArrayRef items = NULL;
    OSStatus status = SecPKCS12Import((__bridge CFDataRef)data, (__bridge CFDictionaryRef)options, &items);
    if (status != errSecSuccess || !items || CFArrayGetCount(items) == 0) {
        if (items) CFRelease(items);
        if (error) {
            *error = MimicSignerError(status, [NSString stringWithFormat:
                @"证书导入失败：密码可能不对，或文件不是有效的 P12 证书（OSStatus %d）", (int)status]);
        }
        return NO;
    }
    NSDictionary *item = (__bridge NSDictionary *)CFArrayGetValueAtIndex(items, 0);
    SecIdentityRef identity = (__bridge SecIdentityRef)item[(__bridge id)kSecImportItemIdentity];
    if (!identity) {
        CFRelease(items);
        if (error) *error = MimicSignerError(-21, @"证书里没有可用的签名身份");
        return NO;
    }
    if (outIdentity) *outIdentity = identity;
    if (outItems) *outItems = items;
    else CFRelease(items);
    return YES;
}

// MARK: - Mach-O 枚举

/// 判断文件是否为需要签名的 Mach-O：arm64 / arm64_32 的瘦二进制或含 arm64 切片的 fat。
/// GPU 二进制（cputype 0x01000013，如 .metallib 内的着色器）跳过。
+ (BOOL)isSignableMachOAtURL:(NSURL *)url {
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:url.path];
    if (!handle) return NO;
    NSData *head = [handle readDataOfLength:4096];
    [handle closeFile];
    if (head.length < 4) return NO;

    const uint32_t kCPUArm64 = 0x0100000c;
    const uint32_t kCPUArm64_32 = 0x0200000c;
    const uint32_t kCPUGPU = 0x01000013;

    uint32_t magic = 0;
    [head getBytes:&magic length:4];

    if (magic == MH_MAGIC_64) {
        if (head.length < sizeof(struct mach_header_64)) return NO;
        struct mach_header_64 header;
        [head getBytes:&header length:sizeof(header)];
        uint32_t cpu = (uint32_t)header.cputype;
        if (cpu == kCPUGPU) return NO;
        return cpu == kCPUArm64 || cpu == kCPUArm64_32;
    }

    if (magic == FAT_CIGAM || magic == FAT_MAGIC) {
        if (head.length < sizeof(struct fat_header)) return NO;
        struct fat_header fatHeader;
        [head getBytes:&fatHeader length:sizeof(fatHeader)];
        BOOL swap = (magic == FAT_CIGAM);
        uint32_t count = swap ? OSSwapBigToHostInt32(fatHeader.nfat_arch) : fatHeader.nfat_arch;
        if (count > 64) count = 64;
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger offset = sizeof(struct fat_header) + i * sizeof(struct fat_arch);
            if (head.length < offset + sizeof(struct fat_arch)) break;
            struct fat_arch arch;
            [head getBytes:&arch range:NSMakeRange(offset, sizeof(arch))];
            uint32_t cpu = swap ? OSSwapBigToHostInt32(arch.cputype) : (uint32_t)arch.cputype;
            if (cpu == kCPUArm64 || cpu == kCPUArm64_32) return YES;
        }
        return NO;
    }

    return NO;
}

/// 枚举包内所有待签名 Mach-O，自深向浅排序（嵌套代码先签，主可执行文件最后签）。
+ (NSArray<NSURL *> *)machOFilesUnderURL:(NSURL *)root {
    NSMutableArray<NSURL *> *result = [NSMutableArray array];
    NSDirectoryEnumerator<NSURL *> *enumerator =
        [NSFileManager.defaultManager enumeratorAtURL:root
                           includingPropertiesForKeys:@[NSURLIsRegularFileKey]
                                              options:0
                                         errorHandler:nil];
    for (NSURL *url in enumerator) {
        NSNumber *isFile = nil;
        [url getResourceValue:&isFile forKey:NSURLIsRegularFileKey error:nil];
        if (!isFile.boolValue) continue;
        if ([self isSignableMachOAtURL:url]) [result addObject:url];
    }
    return [result sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        NSUInteger depthA = a.pathComponents.count;
        NSUInteger depthB = b.pathComponents.count;
        if (depthA != depthB) return depthA > depthB ? NSOrderedAscending : NSOrderedDescending;
        return [a.path compare:b.path];
    }];
}

/// 为文件选签名标识：优先最近一层嵌套包（framework/appex/app）Info.plist 的
/// CFBundleIdentifier，找不到用 fallback（客体 Bundle ID）。
+ (NSString *)identifierForFileAtURL:(NSURL *)fileURL
                             rootURL:(NSURL *)rootURL
                            fallback:(NSString *)fallback
                               cache:(NSMutableDictionary<NSString *, NSString *> *)cache {
    NSString *rootPath = rootURL.path;
    NSURL *dir = [fileURL URLByDeletingLastPathComponent];
    while (dir && [dir.path hasPrefix:rootPath]) {
        NSString *ext = dir.pathExtension.lowercaseString;
        if ([ext isEqualToString:@"framework"] || [ext isEqualToString:@"appex"] || [ext isEqualToString:@"app"]) {
            NSString *cached = cache[dir.path];
            if (cached) return cached.length ? cached : (fallback ?: @"");
            NSDictionary *plist = [NSDictionary dictionaryWithContentsOfURL:
                [dir URLByAppendingPathComponent:@"Info.plist"]];
            NSString *bid = plist[@"CFBundleIdentifier"];
            if ([bid isKindOfClass:NSString.class] && bid.length) {
                cache[dir.path] = bid;
                return bid;
            }
            cache[dir.path] = @"";
        }
        if ([dir.path isEqualToString:rootPath]) break;
        dir = [dir URLByDeletingLastPathComponent];
    }
    return fallback ?: @"";
}

// MARK: - 单文件签名

+ (BOOL)signFileAtURL:(NSURL *)fileURL
             identity:(SecIdentityRef)identity
           identifier:(NSString *)identifier
                  log:(void (^)(NSString *))log
                error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *path = fileURL.path;
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
    NSNumber *permissions = attrs[NSFilePosixPermissions] ?: @(0755);

    // 拷到同级临时目录签名，签完换回原路径，保证是新 inode。
    NSString *tempDirName = [NSString stringWithFormat:@".mimicsign-%@", NSUUID.UUID.UUIDString];
    NSURL *tempDir = [[fileURL URLByDeletingLastPathComponent]
        URLByAppendingPathComponent:tempDirName isDirectory:YES];
    NSURL *tempFile = [tempDir URLByAppendingPathComponent:fileURL.lastPathComponent];

    NSError *localError = nil;
    if (![fm createDirectoryAtURL:tempDir withIntermediateDirectories:YES attributes:nil error:&localError]
        || ![fm copyItemAtURL:fileURL toURL:tempFile error:&localError]) {
        if (error) {
            *error = MimicSignerError(-30, [NSString stringWithFormat:
                @"无法准备待签名副本 %@：%@", path, localError.localizedDescription ?: @"未知错误"]);
        }
        [fm removeItemAtURL:tempDir error:nil];
        return NO;
    }
    [fm setAttributes:@{NSFilePosixPermissions: @(0755)} ofItemAtPath:tempFile.path error:nil];

    BOOL signedOK = NO;
    NSError *signError = nil;
    for (int attempt = 0; attempt < 2 && !signedOK; attempt++) {
        CFTypeRef code = NULL;
        CFTypeRef signer = NULL;
        CFErrorRef cfError = NULL;
        OSStatus status = MimicSecStaticCodeCreateWithPathAndAttributes(
            (__bridge CFURLRef)tempFile, 0, NULL, &code);
        if (status == errSecSuccess) {
            NSDictionary *params = @{
                (__bridge id)MimicKSecCodeSignerIdentity: (__bridge id)identity,
                (__bridge id)MimicKSecCodeSignerIdentifier: identifier ?: @"",
            };
            status = MimicSecCodeSignerCreate((__bridge CFDictionaryRef)params, 0, &signer);
        }
        if (status == errSecSuccess) {
            status = MimicSecCodeSignerAddSignatureWithErrors(signer, code, 0, &cfError);
        }
        if (status == errSecSuccess) {
            signedOK = YES;
        } else {
            if (cfError) {
                signError = CFBridgingRelease(cfError);
                cfError = NULL;
            } else {
                signError = MimicSignerError(status, [NSString stringWithFormat:
                    @"签名失败（OSStatus %d）", (int)status]);
            }
            if (status == errSecInternalComponent && attempt == 0) {
                // 常见原因是证书链缺少 Apple WWDR 中间证书，CMS 建链失败。
                // P12 通常自带完整链；先重试一次，仍失败则在错误里说明。
                if (log) log(@"签名返回 errSecInternalComponent，可能是证书链缺少 Apple WWDR 中间证书；重试一次。");
            } else if (status == errSecInternalComponent) {
                signError = MimicSignerError(status,
                    @"签名失败（errSecInternalComponent）：证书链可能缺少 Apple WWDR 中间证书，请确认 P12 包含完整证书链，或从 SideStore 重新导出证书。");
            }
        }
        if (signer) CFRelease(signer);
        if (code) CFRelease(code);
        if (!signedOK && status != errSecInternalComponent) break;
    }

    if (!signedOK) {
        if (error) *error = signError ?: MimicSignerError(-31, @"签名失败");
        [fm removeItemAtURL:tempDir error:nil];
        return NO;
    }
    if (![self verifyFileAtURL:tempFile]) {
        if (error) {
            *error = MimicSignerError(-32, [NSString stringWithFormat:
                @"签名后校验未通过：%@（签名团队可能与宿主不一致）", path]);
        }
        [fm removeItemAtURL:tempDir error:nil];
        return NO;
    }

    [fm removeItemAtURL:fileURL error:nil];
    if (![fm moveItemAtURL:tempFile toURL:fileURL error:&localError]) {
        if (error) {
            *error = MimicSignerError(-33, [NSString stringWithFormat:
                @"签名文件换回原路径失败 %@：%@", path, localError.localizedDescription ?: @"未知错误"]);
        }
        [fm removeItemAtURL:tempDir error:nil];
        return NO;
    }
    [fm setAttributes:@{NSFilePosixPermissions: permissions} ofItemAtPath:path error:nil];
    [fm removeItemAtURL:tempDir error:nil];
    return YES;
}

// MARK: - 对外签名入口

+ (void)signFiles:(NSArray<NSURL *> *)files
        rootURL:(NSURL *_Nullable)rootURL
     identityData:(NSData *)p12
         password:(NSString *)password
       identifier:(NSString *)identifier
              log:(void (^)(NSString *))log
       completion:(void (^)(BOOL, NSError *_Nullable))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL ok = NO;
        NSError *error = nil;
        if (!MimicResolveSPI()) {
            error = MimicSignerError(-10, @"系统缺少 SecCodeSigner 接口，无法签名");
        } else if (files.count == 0) {
            error = MimicSignerError(-11, @"没有找到可签名的 Mach-O 文件");
        } else {
            SecIdentityRef identity = NULL;
            CFArrayRef items = NULL;
            if ([self importIdentityFromData:p12 password:password
                                    identity:&identity items:&items error:&error]) {
                NSMutableDictionary<NSString *, NSString *> *cache = [NSMutableDictionary dictionary];
                ok = YES;
                for (NSURL *file in files) {
                    NSString *ident = rootURL
                        ? [self identifierForFileAtURL:file rootURL:rootURL fallback:identifier cache:cache]
                        : (identifier ?: @"");
                    if (log) log([NSString stringWithFormat:@"签名 %@（标识 %@）", file.path, ident]);
                    NSError *fileError = nil;
                    if (![self signFileAtURL:file identity:identity identifier:ident log:log error:&fileError]) {
                        ok = NO;
                        error = fileError;
                        if (log) log([NSString stringWithFormat:@"签名失败 %@：%@",
                                      file.path, fileError.localizedDescription ?: @"未知错误"]);
                        break;
                    }
                    if (log) log([NSString stringWithFormat:@"签名并校验通过 %@", file.lastPathComponent]);
                }
            }
            if (items) CFRelease(items);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(ok, error);
        });
    });
}

+ (void)signAppBundleAtURL:(NSURL *)url
              identityData:(NSData *)p12
                  password:(NSString *)password
                identifier:(NSString *)identifier
                       log:(void (^)(NSString *))log
                completion:(void (^)(BOOL, NSError *_Nullable))completion {
    // 枚举在后台做，避免卡主线程：先粗枚举交给统一管线。
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSURL *> *files = [self machOFilesUnderURL:url];
        if (log) {
            log([NSString stringWithFormat:@"在 %@ 中找到 %lu 个需要签名的 Mach-O 文件",
                 url.lastPathComponent, (unsigned long)files.count]);
        }
        [self signFiles:files rootURL:url identityData:p12 password:password
             identifier:identifier log:log completion:completion];
    });
}

+ (void)signFilesAtURLs:(NSArray<NSURL *> *)urls
           identityData:(NSData *)p12
               password:(NSString *)password
             identifier:(NSString *)identifier
                    log:(void (^)(NSString *))log
             completion:(void (^)(BOOL, NSError *_Nullable))completion {
    [self signFiles:urls rootURL:nil identityData:p12 password:password
         identifier:identifier log:log completion:completion];
}

// MARK: - 校验

+ (BOOL)verifyFileAtURL:(NSURL *)url {
    int fd = open(url.path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NO;
    MimicFSignatures sig = {0};
    sig.fs_file_start = 0;
    sig.fs_blob_start = NULL;
    sig.fs_blob_size = 0;
    int result = fcntl(fd, F_CHECK_LV, &sig);
    close(fd);
    return result == 0;
}

// MARK: - 证书信息

+ (NSDictionary *)certificateInfoForData:(NSData *)p12
                                password:(NSString *)password
                                   error:(NSError **)error {
    MimicResolveSPI();
    SecIdentityRef identity = NULL;
    CFArrayRef items = NULL;
    if (![self importIdentityFromData:p12 password:password
                             identity:&identity items:&items error:error]) {
        return nil;
    }
    NSString *team = @"";
    NSString *name = @"";
    NSDate *expiry = nil;
    SecCertificateRef cert = NULL;
    if (SecIdentityCopyCertificate(identity, &cert) == errSecSuccess && cert) {
        if (MimicSecCertificateCopyOrganizationalUnit) {
            CFArrayRef units = MimicSecCertificateCopyOrganizationalUnit(cert);
            if (units) {
                NSArray *array = CFBridgingRelease(units);
                id first = array.firstObject;
                if ([first isKindOfClass:NSString.class]) team = first;
            }
        }
        if (MimicSecCertificateNotValidAfter) {
            expiry = [NSDate dateWithTimeIntervalSinceReferenceDate:MimicSecCertificateNotValidAfter(cert)];
        }
        CFStringRef summary = SecCertificateCopySubjectSummary(cert);
        if (summary) name = CFBridgingRelease(summary);
        CFRelease(cert);
    }
    if (items) CFRelease(items);

    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[@"team"] = team ?: @"";
    info[@"name"] = name ?: @"";
    if (expiry) info[@"expiry"] = expiry;
    return info;
}

// MARK: - App Group 解析

+ (NSString *)resolvedGroupIDContaining:(NSString *)needle {
    MimicResolveSPI();
    if (MimicSecTaskCreateFromSelf && MimicSecTaskCopyValueForEntitlement) {
        CFTypeRef task = MimicSecTaskCreateFromSelf(kCFAllocatorDefault);
        if (task) {
            CFErrorRef cfError = NULL;
            CFTypeRef value = MimicSecTaskCopyValueForEntitlement(
                task, CFSTR("com.apple.security.application-groups"), &cfError);
            if (cfError) CFRelease(cfError);
            NSString *found = nil;
            if (value) {
                NSArray *groups = CFBridgingRelease(value);
                for (id group in groups) {
                    if ([group isKindOfClass:NSString.class]
                        && [group rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound) {
                        found = group;
                        break;
                    }
                }
            }
            CFRelease(task);
            if (found) return found;
        }
    }
    NSString *lower = needle.lowercaseString;
    if ([lower containsString:@"mimicstore"]) return @"group.com.jonny.mimicstore";
    if ([lower containsString:@"sidestore"]) return @"group.com.SideStore.SideStore";
    if ([lower containsString:@"altstore"]) return @"group.com.rileytestut.AltStore";
    return nil;
}

+ (NSString *)resolvedAppGroupID {
    return [self resolvedGroupIDContaining:@"mimicstore"] ?: @"group.com.jonny.mimicstore";
}

@end
