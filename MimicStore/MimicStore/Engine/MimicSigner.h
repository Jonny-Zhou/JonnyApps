//
//  MimicSigner.h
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
//  宿主侧代码签名：用 SecCodeSigner SPI 给客体应用包与模块（dylib）签名，
//  用 F_CHECK_LV 做库校验级签名验证。原始实现，未复制任何第三方代码。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MimicSigner : NSObject

/// 给整个应用包签名：枚举包内 Mach-O（arm64 / fat），自深向浅逐个签名并校验。
/// identifier 为主可执行文件标识（通常传客体 Bundle ID）；嵌套 framework/appex
/// 会优先使用各自 Info.plist 的 CFBundleIdentifier。
/// completion 在主队列回调；log 在后台队列回调，调用方需自行保证线程安全。
+ (void)signAppBundleAtURL:(NSURL *)url
              identityData:(NSData *)p12
                  password:(NSString *)password
                identifier:(NSString *)identifier
                       log:(void (^)(NSString *message))log
                completion:(void (^)(BOOL success, NSError *_Nullable error))completion
    NS_SWIFT_NAME(signAppBundle(at:identityData:password:identifier:log:completion:));

/// 给一组文件逐个签名（模块 dylib 用），标识统一用 identifier。
+ (void)signFilesAtURLs:(NSArray<NSURL *> *)urls
           identityData:(NSData *)p12
               password:(NSString *)password
             identifier:(NSString *)identifier
                    log:(void (^)(NSString *message))log
             completion:(void (^)(BOOL success, NSError *_Nullable error))completion
    NS_SWIFT_NAME(signFiles(at:identityData:password:identifier:log:completion:));

/// 库校验级签名验证：fcntl F_CHECK_LV 覆盖整个文件。
/// 签名团队与宿主不一致（例如未重签的原厂签名）时返回 NO。
+ (BOOL)verifyFileAtURL:(NSURL *)url
    NS_SWIFT_NAME(verifyFile(at:));

/// 读取 P12 证书信息：返回 {team: NSString, expiry: NSDate, name: NSString}。
+ (NSDictionary *_Nullable)certificateInfoForData:(NSData *)p12
                                         password:(NSString *)password
                                            error:(NSError **)error
    NS_SWIFT_NAME(certificateInfo(forData:password:));

/// 解析当前进程实际生效的 MimicStore App Group 标识。
/// SideStore/AltStore 签名时会给组标识追加团队后缀，声明值可能失效，
/// 因此经 SecTask 读取 entitlements 里的 application-groups 再匹配。
+ (NSString *)resolvedAppGroupID
    NS_SWIFT_NAME(resolvedAppGroupID());

/// 在 entitlements 的 application-groups 中找包含 needle 的组标识，找不到返回 nil
///（mimicstore/sidestore/altstore 三种常见情况有声明值兜底）。
+ (NSString *_Nullable)resolvedGroupIDContaining:(NSString *)needle
    NS_SWIFT_NAME(resolvedGroupID(containing:));

@end

NS_ASSUME_NONNULL_END
