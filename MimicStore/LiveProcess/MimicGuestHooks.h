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

// 安装 guest 隔离钩子: UserDefaults / app group 容器 / 钥匙串 /
// IDFV / dlopen 路径重写。幂等, 重复调用直接返回。
// containerPath: guest 容器 (HOME); guestBID: guest 的 bundle id;
// appGroupPath: 宿主 app group 容器路径 (可为 nil)。
void MimicGuestHooksInit(NSString *containerPath, NSString *guestBID, NSString *appGroupPath);
