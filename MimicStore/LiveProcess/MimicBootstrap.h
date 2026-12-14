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

// guest 启动入口: 完成 bundle/进程身份覆写、钩子安装后 dlopen guest
// 并跳到其 LC_MAIN。appInfo 由宿主经 NSExtension 传入, 键包括:
// guestBundlePath, containerPath, hostHomePath, guestBID, guestName,
// bookmarks, tweakPaths, appGroupPath, appGroupID, hostBID。
int MimicBootstrapMain(int argc, char *argv[], NSDictionary *appInfo);

// 以下访问器供 MimicGuestHooks 等模块读取启动期保存的上下文。
// MimicBootstrapMain 完成初始化后均非空 (appInfo 缺失的键除外)。
NSBundle *MimicHostBundle(void);        // 覆写前的宿主 mainBundle
NSBundle *MimicGuestBundle(void);       // guest 的 NSBundle
NSDictionary *MimicAppInfo(void);       // 宿主传入的 appInfo 原件
NSString *MimicGuestBundleID(void);     // guestBID
NSString *MimicGuestBundlePath(void);   // guestBundlePath
NSString *MimicContainerPath(void);     // containerPath (guest 的 HOME)
NSString *MimicAppGroupPath(void);      // appGroupPath (宿主 app group 容器)
NSString *MimicAppGroupID(void);        // appGroupID (宿主 app group 标识)
NSString *MimicHostBundleID(void);      // hostBID
