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
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---------------------------------------------------------------------------
// aarch64 指令模拟 (仅覆盖本引擎需要的几条指令)
// ---------------------------------------------------------------------------

// 模拟 adrp: 返回 adrp 计算出的页基址; 不是 adrp 时返回 0
uint64_t MimicEmulateADRP(uint32_t instruction, uint64_t pc);

// 模拟 adrp + add(immediate) 组合: 返回最终地址; 不匹配时返回 0
uint64_t MimicEmulateADRPAdd(uint32_t adrpInstruction, uint32_t addInstruction, uint64_t pc);

// 模拟 adrp + ldr(unsigned offset, 64-bit) 组合:
// 返回 ldr 要读取的内存地址 (即被加载全局变量的地址); 不匹配时返回 0
uint64_t MimicEmulateADRPLdr(uint32_t adrpInstruction, uint32_t ldrInstruction, uint64_t pc);

// 计算 tbnz 的跳转目标地址; 不是 tbnz 时返回 0
uint64_t MimicTBNZJumpAddress(uint32_t instruction, uint64_t pc);

// ---------------------------------------------------------------------------
// 受保护的指针写入
// ---------------------------------------------------------------------------

// 把 value 写进 slot (slot 指向的内存可能只读, 例如 __DATA_CONST 或 TPRO 页)。
// 先查区域保护属性: 可写则直写; 否则 vm_protect 成 RW 写完再还原;
// vm_protect 失败时退到 TPRO 的 per-thread RW 模式。成功返回 YES。
BOOL MimicWritePointer(void **slot, void *value);

// ---------------------------------------------------------------------------
// GOT / 惰性指针重绑定 (fishhook 风格)
// ---------------------------------------------------------------------------

// 把所有镜像中名为 name 的导入符号槽位改指向 replacement。
// name 可带可不带前导下划线。original 非空且 *original 为 NULL 时,
// 会填入原始实现地址 (优先 dlsym 解析结果, 否则取第一个槽位的旧值)。
// 注册后新加载的镜像也会自动应用 (内部注册了 add-image 回调)。
// 使用 chained fixups 的镜像会被跳过 (其槽位由 dyld 以链式格式管理)。
void MimicRebindSymbol(const char *name, void *replacement, void **original);

// ---------------------------------------------------------------------------
// dyld API 表钩子
// ---------------------------------------------------------------------------

// 钩住 libdyld 的某个 API (例如 "dlopen" / "_NSGetExecutablePath"):
// 解析其 arm64 thunk 找到 API 表槽位并替换。original 语义同 MimicRebindSymbol。
// 恢复时再次调用本函数, replacement 传回原来的 original 即可。
BOOL MimicHookDyldAPI(const char *apiName, void *replacement, void **original);

// 安装 "吞掉 UIKit dlopen" 的 dyld API 钩子, 在 NSExtensionMain 里调用。
// NSExtensionMain 加载 UIKit 时返回 RTLD_MAIN_ONLY, 使其转而调用
// 本进程导出的 UIApplicationMain; 钩子在吞掉一次后自动恢复。
void MimicInstallDyldDlopenHook(void);

// 覆写 dyld 记录的主可执行文件路径 (影响 _NSGetExecutablePath 与
// @executable_path 的解析)。newPath 会被 strdup 一份常驻保存。
void MimicOverwriteExecutablePath(const char *newPath);

#ifdef __cplusplus
}
#endif
