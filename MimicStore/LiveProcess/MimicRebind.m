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

#import "MimicRebind.h"

#import <dlfcn.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <mach/vm_param.h>
#import <mach/vm_region.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <pthread.h>
#import <stdlib.h>
#import <string.h>

#ifndef RTLD_MAIN_ONLY
#define RTLD_MAIN_ONLY ((void *)-5)
#endif

// TPRO 相关 SPI (iOS 17+)。SDK 存根未导出这些符号，运行时 dlsym 解析，
// 解析不到时指针为 NULL，调用前判空安全降级。
typedef bool (*MimicTPROSupportedFn)(void);
typedef void (*MimicTPROFn)(void);
static MimicTPROSupportedFn MimicTPROSupported(void) {
    static MimicTPROSupportedFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fn = (MimicTPROSupportedFn)dlsym(RTLD_DEFAULT, "os_tpro_is_supported"); });
    return fn;
}
static MimicTPROFn MimicTPROToRW(void) {
    static MimicTPROFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fn = (MimicTPROFn)dlsym(RTLD_DEFAULT, "os_thread_self_restrict_tpro_to_rw"); });
    return fn;
}
static MimicTPROFn MimicTPROToRO(void) {
    static MimicTPROFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fn = (MimicTPROFn)dlsym(RTLD_DEFAULT, "os_thread_self_restrict_tpro_to_ro"); });
    return fn;
}

// ---------------------------------------------------------------------------
// aarch64 指令模拟
// ---------------------------------------------------------------------------

uint64_t MimicEmulateADRP(uint32_t instruction, uint64_t pc) {
    // adrp 编码: 1 immlo(2) 10000 immhi(19) Rd(5)
    if ((instruction & 0x9F000000) != 0x90000000) {
        return 0;
    }
    int32_t imm21 = (int32_t)(((instruction >> 5) & 0x7FFFF) << 2) |
                    (int32_t)((instruction >> 29) & 0x3);
    if (imm21 & 0x100000) {
        imm21 |= (int32_t)0xFFE00000; // 21 位符号扩展
    }
    return (pc & ~0xFFFULL) + ((int64_t)imm21 << 12);
}

uint64_t MimicEmulateADRPAdd(uint32_t adrpInstruction, uint32_t addInstruction, uint64_t pc) {
    uint64_t page = MimicEmulateADRP(adrpInstruction, pc);
    if (!page) {
        return 0;
    }
    // add (immediate, 64-bit): 1 0 0 100010 sh(2) imm12(12) Rn(5) Rd(5)
    if ((addInstruction & 0xFF000000) != 0x91000000) {
        return 0;
    }
    uint32_t addSource = (addInstruction >> 5) & 0x1F;
    if (addSource != (adrpInstruction & 0x1F)) {
        return 0; // add 的源寄存器必须接 adrp 的目标寄存器
    }
    uint32_t shift = (addInstruction >> 22) & 0x3;
    if (shift > 1) {
        return 0;
    }
    uint32_t imm12 = (addInstruction >> 10) & 0xFFF;
    return page + (shift ? ((uint64_t)imm12 << 12) : (uint64_t)imm12);
}

uint64_t MimicEmulateADRPLdr(uint32_t adrpInstruction, uint32_t ldrInstruction, uint64_t pc) {
    uint64_t page = MimicEmulateADRP(adrpInstruction, pc);
    if (!page) {
        return 0;
    }
    // ldr (unsigned offset, 64-bit): 11 111 0 01 imm12(12) Rn(5) Rt(5), 偏移 = imm12 << 3
    if ((ldrInstruction & 0xFFC00000) != 0xF9400000) {
        return 0;
    }
    uint32_t ldrBase = (ldrInstruction >> 5) & 0x1F;
    if (ldrBase != (adrpInstruction & 0x1F)) {
        return 0;
    }
    uint32_t imm12 = ((ldrInstruction >> 10) & 0xFFF) << 3;
    return page + imm12;
}

uint64_t MimicTBNZJumpAddress(uint32_t instruction, uint64_t pc) {
    // tbnz 编码: b5(1) 011011 1 b40(5) imm14(14) Rt(5)
    if ((instruction & 0x7F000000) != 0x37000000) {
        return 0;
    }
    int32_t imm14 = (int32_t)((instruction >> 5) & 0x3FFF);
    if (imm14 & 0x2000) {
        imm14 |= (int32_t)0xFFFFC000; // 14 位符号扩展
    }
    return pc + (int64_t)imm14 * 4;
}

// ---------------------------------------------------------------------------
// 受保护的指针写入
// ---------------------------------------------------------------------------

BOOL MimicWritePointer(void **slot, void *value) {
    if (!slot) {
        return NO;
    }
    if (*slot == value) {
        return YES;
    }

    vm_address_t address = (vm_address_t)slot;
    vm_address_t regionAddress = address;
    vm_size_t regionSize = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t infoCount = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objectName = MACH_PORT_NULL;
    kern_return_t kr = vm_region_64(mach_task_self(), &regionAddress, &regionSize,
                                    VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info,
                                    &infoCount, &objectName);
    if (objectName != MACH_PORT_NULL) {
        mach_port_deallocate(mach_task_self(), objectName);
    }
    vm_prot_t originalProtection = (kr == KERN_SUCCESS) ? info.protection : VM_PROT_READ;

    if (kr == KERN_SUCCESS && (info.protection & VM_PROT_WRITE)) {
        *slot = value;
        return YES;
    }

    vm_address_t page = address & ~(vm_address_t)(vm_page_size - 1);
    kr = vm_protect(mach_task_self(), page, vm_page_size, FALSE,
                    VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr == KERN_SUCCESS) {
        *slot = value;
        vm_protect(mach_task_self(), page, vm_page_size, FALSE, originalProtection);
        return YES;
    }

    // TPRO 页无法 vm_protect, 改用 per-thread 的 TPRO RW 模式
    MimicTPROSupportedFn tproSupported = MimicTPROSupported();
    MimicTPROFn tproRW = MimicTPROToRW();
    MimicTPROFn tproRO = MimicTPROToRO();
    if (tproSupported && tproSupported() && tproRW && tproRO) {
        tproRW();
        *slot = value;
        tproRO();
        return YES;
    }

    NSLog(@"[Mimic] MimicWritePointer 写 %p 失败 (kr=%d)", slot, kr);
    return NO;
}

// ---------------------------------------------------------------------------
// dyld API 表钩子
// ---------------------------------------------------------------------------

typedef struct {
    char name[64];
    void **slot;
} MimicDyldAPISlotEntry;

#define MIMIC_MAX_DYLD_API_SLOTS 16
static MimicDyldAPISlotEntry sDyldAPISlots[MIMIC_MAX_DYLD_API_SLOTS];
static int sDyldAPISlotCount = 0;

// 解析 libdyld thunk, 找到 API 表中对应函数的槽位地址。
// thunk 的典型形状 (dyld4):
//   adrp x8, dyld4::gAPIs@PAGE
//   ldr  x0, [x8, #gAPIs@PAGEOFF]   ; x0 = API 实例
//   ldr  x16, [x0]                  ; x16 = 虚表
//   ldr  x16, [x16, #slot]          ; x16 = 目标函数
//   br   x16
// arm64e 上 slot 偏移可能先用 movz 物化再 add; 也有直接 ldr x16,[x0,#slot]
// 的扁平表形状。下面把这几种都认出来。
static void **MimicFindDyldAPISlot(const char *apiName) {
    for (int i = 0; i < sDyldAPISlotCount; i++) {
        if (strcmp(sDyldAPISlots[i].name, apiName) == 0) {
            return sDyldAPISlots[i].slot;
        }
    }

    uint32_t *thunk = (uint32_t *)dlsym(RTLD_DEFAULT, apiName);
    if (!thunk) {
        NSLog(@"[Mimic] dlsym 找不到 dyld API: %s", apiName);
        return NULL;
    }

    void **foundSlot = NULL;
    for (int i = 0; i < 64 && !foundSlot; i++) {
        uint32_t adrp = thunk[i];
        uint32_t ldr = thunk[i + 1];
        if ((adrp & 0x9F000000) != 0x90000000) continue;
        if ((ldr & 0xFFC00000) != 0xF9400000) continue;
        if ((adrp & 0x1F) != ((ldr >> 5) & 0x1F)) continue;

        uint64_t gAPIsAddress = MimicEmulateADRPLdr(adrp, ldr, (uint64_t)&thunk[i]);
        if (!gAPIsAddress) continue;
        void *apiInstance = *(void **)gAPIsAddress;
        if (!apiInstance) continue;
        void *vtable = *(void **)apiInstance;
        if (!vtable) continue;

        // 在 adrp+ldr 之后几条指令里找槽位加载
        for (int j = i + 2; j < i + 10; j++) {
            uint32_t inst = thunk[j];

            // arm64e: movz w?, #slotOffset
            if ((inst & 0x7F800000) == 0x52800000) {
                uint32_t imm16 = (inst >> 5) & 0xFFFF;
                foundSlot = (void **)((uint8_t *)vtable + imm16);
                break;
            }
            // arm64e: ldr x16, [x16, #imm9]! (pre-index)
            if ((inst & 0xFFE00C00) == 0xF8400C00) {
                int32_t imm9 = (int32_t)((inst >> 12) & 0x1FF);
                if (imm9 & 0x100) imm9 |= (int32_t)0xFFFFFE00;
                foundSlot = (void **)((uint8_t *)vtable + imm9);
                break;
            }
            // ldr (unsigned offset, 64-bit)
            if ((inst & 0xFFC00000) == 0xF9400000) {
                uint32_t rn = (inst >> 5) & 0x1F;
                uint32_t imm = ((inst >> 10) & 0xFFF) << 3;
                if (rn == 16) {
                    // ldr x16, [x16, #slot] — 虚表槽位
                    foundSlot = (void **)((uint8_t *)vtable + imm);
                    break;
                }
                if (rn == 0 && imm != 0) {
                    // ldr x16, [x0, #slot] — 扁平表槽位
                    foundSlot = (void **)((uint8_t *)apiInstance + imm);
                    break;
                }
                // rn == 0 && imm == 0 是 ldr x16, [x0] (取虚表), 继续看下一条
            }
        }
    }

    if (!foundSlot) {
        NSLog(@"[Mimic] 解析 dyld API thunk 失败: %s", apiName);
        return NULL;
    }

    if (sDyldAPISlotCount < MIMIC_MAX_DYLD_API_SLOTS) {
        MimicDyldAPISlotEntry *entry = &sDyldAPISlots[sDyldAPISlotCount++];
        strlcpy(entry->name, apiName, sizeof(entry->name));
        entry->slot = foundSlot;
    }
    return foundSlot;
}

BOOL MimicHookDyldAPI(const char *apiName, void *replacement, void **original) {
    if (!apiName || !replacement) {
        return NO;
    }
    void **slot = MimicFindDyldAPISlot(apiName);
    if (!slot) {
        return NO;
    }
    if (original && *original == NULL) {
        *original = *slot;
    }
    // dyld API 虚表位于 TPRO 只读区且条目未经 PAC 签名 (thunk 以 br 跳转),
    // 直接写原始函数指针即可。
    return MimicWritePointer(slot, replacement);
}

// ---------------------------------------------------------------------------
// UIKit dlopen 吞没钩子
// ---------------------------------------------------------------------------

static void *(*sOriginalDyldDlopen)(void *apiInstance, const char *path, int mode) = NULL;

static void *MimicDyldDlopenHook(void *apiInstance, const char *path, int mode) {
    static const char *kUIKitPath = "/System/Library/Frameworks/UIKit.framework/UIKit";
    if (path && strncmp(path, kUIKitPath, strlen(kUIKitPath)) == 0) {
        // 吞掉这次 UIKit 加载并恢复原始 dlopen。
        // 返回 RTLD_MAIN_ONLY 后, NSExtensionMain 会在主镜像里找
        // UIApplicationMain, 正好命中本进程导出的假实现。
        MimicHookDyldAPI("dlopen", (void *)sOriginalDyldDlopen, (void **)&sOriginalDyldDlopen);
        return RTLD_MAIN_ONLY;
    }
    __attribute__((musttail)) return sOriginalDyldDlopen(apiInstance, path, mode);
}

void MimicInstallDyldDlopenHook(void) {
    if (!MimicHookDyldAPI("dlopen", (void *)MimicDyldDlopenHook, (void **)&sOriginalDyldDlopen)) {
        NSLog(@"[Mimic] 安装 dyld dlopen 钩子失败");
    }
}

// ---------------------------------------------------------------------------
// 覆写主可执行文件路径
// ---------------------------------------------------------------------------

static void *sOriginalNSGetExecutablePath = NULL;
static char *sOverwrittenExecutablePath = NULL;

// dyld API 形式的 _NSGetExecutablePath 钩子。正常调用时 buf 是输出缓冲,
// 但我们触发它时把新路径塞进 buf、size 传 NULL, 钩子据此改写
// dyldConfig 里的 mainExecutablePath。
static int MimicNSGetExecutablePathHook(void *apiInstance, char *buf, uint32_t *size) {
    (void)size;
    const char *newPath = buf;
    if (!apiInstance || !newPath) {
        return -1;
    }
    // DyldAPI 布局: +0x8 是 DyldConfig 指针
    void *config = *(void **)((uint8_t *)apiInstance + 0x8);
    if (!config) {
        return -1;
    }
    // mainExecutablePath: iOS 15~18.3 在 +0x10, iOS 18.4+ 在 +0x20
    char **slot = NULL;
    char *candidate10 = *(char **)((uint8_t *)config + 0x10);
    char *candidate20 = *(char **)((uint8_t *)config + 0x20);
    if (candidate10 && candidate10[0] == '/') {
        slot = (char **)((uint8_t *)config + 0x10);
    } else if (candidate20 && candidate20[0] == '/') {
        slot = (char **)((uint8_t *)config + 0x20);
    }
    if (!slot) {
        NSLog(@"[Mimic] 找不到 dyldConfig.mainExecutablePath 槽位");
        return -1;
    }
    if (!MimicWritePointer((void **)slot, (void *)newPath)) {
        return -1;
    }
    // iOS 27+ 还缓存了路径长度, 在 +0x28
    static int sOSMajorVersion = -1;
    if (sOSMajorVersion < 0) {
        sOSMajorVersion = (int)[NSProcessInfo processInfo].operatingSystemVersion.majorVersion;
    }
    if (sOSMajorVersion >= 27) {
        MimicWritePointer((void **)((uint8_t *)config + 0x28), (void *)(uintptr_t)strlen(newPath));
    }
    return 0;
}

void MimicOverwriteExecutablePath(const char *newPath) {
    if (!newPath) {
        return;
    }
    free(sOverwrittenExecutablePath);
    sOverwrittenExecutablePath = strdup(newPath);

    if (!MimicHookDyldAPI("_NSGetExecutablePath", (void *)MimicNSGetExecutablePathHook,
                          &sOriginalNSGetExecutablePath)) {
        NSLog(@"[Mimic] 钩住 _NSGetExecutablePath 失败");
        return;
    }
    // 触发一次钩子完成覆写, 然后恢复原始实现
    _NSGetExecutablePath(sOverwrittenExecutablePath, NULL);
    MimicHookDyldAPI("_NSGetExecutablePath", sOriginalNSGetExecutablePath,
                     &sOriginalNSGetExecutablePath);
}

// ---------------------------------------------------------------------------
// GOT / 惰性指针重绑定
// ---------------------------------------------------------------------------

typedef struct {
    char name[160];      // 带前导下划线的符号名
    void *replacement;
    void **original;
} MimicRebindEntry;

#define MIMIC_MAX_REBINDS 64
static MimicRebindEntry sRebindEntries[MIMIC_MAX_REBINDS];
static int sRebindEntryCount = 0;
static BOOL sRebindCallbackRegistered = NO;
static pthread_mutex_t sRebindMutex = PTHREAD_MUTEX_INITIALIZER;

static uint64_t MimicReadULEB(const uint8_t **cursor, const uint8_t *end) {
    uint64_t result = 0;
    int shift = 0;
    while (*cursor < end) {
        uint8_t byte = **cursor;
        (*cursor)++;
        result |= (uint64_t)(byte & 0x7F) << shift;
        if (!(byte & 0x80)) {
            break;
        }
        shift += 7;
        if (shift >= 64) {
            break;
        }
    }
    return result;
}

static int64_t MimicReadSLEB(const uint8_t **cursor, const uint8_t *end) {
    int64_t result = 0;
    int shift = 0;
    uint8_t byte = 0;
    while (*cursor < end) {
        byte = **cursor;
        (*cursor)++;
        result |= (int64_t)(byte & 0x7F) << shift;
        shift += 7;
        if (!(byte & 0x80)) {
            break;
        }
        if (shift >= 64) {
            break;
        }
    }
    if (shift < 64 && (byte & 0x40)) {
        result |= -(1LL << shift);
    }
    return result;
}

static void MimicAddSlot(void ***slots, size_t *count, size_t *capacity, void **slot) {
    for (size_t i = 0; i < *count; i++) {
        if ((*slots)[i] == slot) {
            return;
        }
    }
    if (*count == *capacity) {
        *capacity = *capacity ? *capacity * 2 : 16;
        *slots = realloc(*slots, *capacity * sizeof(void *));
    }
    (*slots)[(*count)++] = slot;
}

static void MimicRecordBind(void ***slots, size_t *count, size_t *capacity,
                            const struct segment_command_64 **segments, uint32_t segmentCount,
                            intptr_t slide, uint32_t segmentIndex, uint64_t segmentOffset,
                            uint8_t bindType, const char *symbolName, const char *targetName) {
    if (bindType != BIND_TYPE_POINTER) {
        return;
    }
    if (!symbolName || strcmp(symbolName, targetName) != 0) {
        return;
    }
    if (segmentIndex >= segmentCount) {
        return;
    }
    void **slot = (void **)(slide + segments[segmentIndex]->vmaddr + segmentOffset);
    MimicAddSlot(slots, count, capacity, slot);
}

// 解析一条 bind opcode 流, 收集目标符号的槽位。
static void MimicCollectBindStreamSlots(const uint8_t *stream, size_t streamSize,
                                        const struct segment_command_64 **segments, uint32_t segmentCount,
                                        intptr_t slide, const char *targetName,
                                        void ***slots, size_t *slotCount, size_t *slotCapacity) {
    if (!stream || streamSize == 0) {
        return;
    }
    const uint8_t *cursor = stream;
    const uint8_t *end = stream + streamSize;
    const char *symbolName = NULL;
    uint8_t bindType = 0;
    uint32_t segmentIndex = 0;
    uint64_t segmentOffset = 0;

    while (cursor < end) {
        uint8_t byte = *cursor++;
        uint8_t opcode = byte & BIND_OPCODE_MASK;
        uint8_t immediate = byte & BIND_IMMEDIATE_MASK;
        switch (opcode) {
            case BIND_OPCODE_DONE:
                // lazy 流里 DONE 只是条目分隔, 继续解析到流尾
                break;
            case BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM: {
                symbolName = (const char *)cursor;
                size_t length = strlen(symbolName);
                cursor += length + 1;
                if (cursor > end) {
                    return;
                }
                break;
            }
            case BIND_OPCODE_SET_TYPE_IMM:
                bindType = immediate;
                break;
            case BIND_OPCODE_SET_ADDEND_SLEB:
                (void)MimicReadSLEB(&cursor, end);
                break;
            case BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB:
                segmentIndex = immediate;
                segmentOffset = MimicReadULEB(&cursor, end);
                break;
            case BIND_OPCODE_ADD_ADDR_ULEB:
                segmentOffset += MimicReadULEB(&cursor, end);
                break;
            case BIND_OPCODE_DO_BIND:
                MimicRecordBind(slots, slotCount, slotCapacity, segments, segmentCount, slide,
                                segmentIndex, segmentOffset, bindType, symbolName, targetName);
                segmentOffset += sizeof(void *);
                break;
            case BIND_OPCODE_DO_BIND_ADD_ADDR_ULEB:
                MimicRecordBind(slots, slotCount, slotCapacity, segments, segmentCount, slide,
                                segmentIndex, segmentOffset, bindType, symbolName, targetName);
                segmentOffset += MimicReadULEB(&cursor, end) + sizeof(void *);
                break;
            case BIND_OPCODE_DO_BIND_ADD_ADDR_IMM_SCALED:
                MimicRecordBind(slots, slotCount, slotCapacity, segments, segmentCount, slide,
                                segmentIndex, segmentOffset, bindType, symbolName, targetName);
                segmentOffset += (uint64_t)immediate * sizeof(void *) + sizeof(void *);
                break;
            case BIND_OPCODE_DO_BIND_ULEB_TIMES_SKIPPING_ULEB: {
                uint64_t bindCount = MimicReadULEB(&cursor, end);
                uint64_t skip = MimicReadULEB(&cursor, end);
                for (uint64_t i = 0; i < bindCount; i++) {
                    MimicRecordBind(slots, slotCount, slotCapacity, segments, segmentCount, slide,
                                    segmentIndex, segmentOffset, bindType, symbolName, targetName);
                    segmentOffset += skip + sizeof(void *);
                }
                break;
            }
            case BIND_OPCODE_THREADED:
                if (immediate == BIND_SUBOPCODE_THREADED_SET_BIND_ORDINAL_TABLE_SIZE_ULEB) {
                    (void)MimicReadULEB(&cursor, end);
                } else if (immediate == BIND_SUBOPCODE_THREADED_APPLY) {
                    // threaded 模式下后续 bind 靠序号表定位符号, 无法只靠
                    // SET_SYMBOL 跟踪; 停掉这条流, 间接符号表路径仍可覆盖。
                    NSLog(@"[Mimic] bind 流进入 threaded 模式, 跳过该流的 opcode 解析");
                    return;
                }
                break;
            default:
                NSLog(@"[Mimic] 未知 bind opcode 0x%02x, 停止解析该流", opcode);
                return;
        }
    }
}

// 对单个镜像应用一条重绑定。返回修补的槽位数; 镜像使用 chained fixups 时返回 -1。
static int MimicApplyRebindEntryToImage(MimicRebindEntry *entry, const struct mach_header *mh,
                                        intptr_t slide, const char *imageName) {
    if (!mh || mh->magic != MH_MAGIC_64) {
        return 0;
    }
    const struct mach_header_64 *header = (const struct mach_header_64 *)mh;

    const struct segment_command_64 *segments[64];
    uint32_t segmentCount = 0;
    const struct segment_command_64 *linkedit = NULL;
    const struct dyld_info_command *dyldInfo = NULL;
    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;
    BOOL hasChainedFixups = NO;

    const uint8_t *commandCursor = (const uint8_t *)header + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *command = (const struct load_command *)commandCursor;
        if (command->cmdsize < sizeof(struct load_command)) {
            break;
        }
        switch (command->cmd) {
            case LC_SEGMENT_64: {
                const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
                if (segmentCount < 64) {
                    segments[segmentCount++] = segment;
                }
                if (strncmp(segment->segname, "__LINKEDIT", 16) == 0) {
                    linkedit = segment;
                }
                break;
            }
            case LC_DYLD_INFO:
            case LC_DYLD_INFO_ONLY:
                dyldInfo = (const struct dyld_info_command *)command;
                break;
            case LC_SYMTAB:
                symtab = (const struct symtab_command *)command;
                break;
            case LC_DYSYMTAB:
                dysymtab = (const struct dysymtab_command *)command;
                break;
#ifdef LC_DYLD_CHAINED_FIXUPS
            case LC_DYLD_CHAINED_FIXUPS:
                hasChainedFixups = YES;
                break;
#endif
            default:
                break;
        }
        commandCursor += command->cmdsize;
    }

    if (hasChainedFixups) {
        // chained fixups 的槽位编码了链式元数据, 直接改写会破坏链;
        // 跳过 GOT 路径, dyld API 钩子仍可覆盖 dlopen 等关键入口。
        (void)imageName;
        return -1;
    }

    // __LINKEDIT 在内存中的基址: 文件偏移 -> slide + vmaddr - fileoff + off
    const uint8_t *linkeditBase = linkedit
        ? (const uint8_t *)(slide + linkedit->vmaddr - linkedit->fileoff)
        : (const uint8_t *)header;

    void **slots = NULL;
    size_t slotCount = 0;
    size_t slotCapacity = 0;

    // 路径一: bind / weak bind / lazy bind opcode 流
    if (dyldInfo) {
        MimicCollectBindStreamSlots(linkeditBase + dyldInfo->bind_off, dyldInfo->bind_size,
                                    segments, segmentCount, slide, entry->name,
                                    &slots, &slotCount, &slotCapacity);
        MimicCollectBindStreamSlots(linkeditBase + dyldInfo->weak_bind_off, dyldInfo->weak_bind_size,
                                    segments, segmentCount, slide, entry->name,
                                    &slots, &slotCount, &slotCapacity);
        MimicCollectBindStreamSlots(linkeditBase + dyldInfo->lazy_bind_off, dyldInfo->lazy_bind_size,
                                    segments, segmentCount, slide, entry->name,
                                    &slots, &slotCount, &slotCapacity);
    }

    // 路径二: 间接符号表 + __la_symbol_ptr / __got 节
    if (symtab && dysymtab && dysymtab->nindirectsyms > 0) {
        const struct nlist_64 *symbols = (const struct nlist_64 *)(linkeditBase + symtab->symoff);
        const char *strings = (const char *)(linkeditBase + symtab->stroff);
        const uint32_t *indirectSymbols = (const uint32_t *)(linkeditBase + dysymtab->indirectsymoff);
        for (uint32_t s = 0; s < segmentCount; s++) {
            const struct segment_command_64 *segment = segments[s];
            const struct section_64 *sections =
                (const struct section_64 *)((const uint8_t *)segment + sizeof(struct segment_command_64));
            for (uint32_t j = 0; j < segment->nsects; j++) {
                const struct section_64 *section = &sections[j];
                uint32_t sectionType = section->flags & SECTION_TYPE;
                if (sectionType != S_LAZY_SYMBOL_POINTERS && sectionType != S_NON_LAZY_SYMBOL_POINTERS) {
                    continue;
                }
                uint64_t pointerCount = section->size / sizeof(void *);
                for (uint64_t k = 0; k < pointerCount; k++) {
                    uint32_t symbolIndex = indirectSymbols[section->reserved1 + k];
                    if (symbolIndex & (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) {
                        continue;
                    }
                    if (symbolIndex >= symtab->nsyms) {
                        continue;
                    }
                    const char *name = strings + symbols[symbolIndex].n_un.n_strx;
                    if (strcmp(name, entry->name) != 0) {
                        continue;
                    }
                    void **slot = (void **)(slide + section->addr + k * sizeof(void *));
                    MimicAddSlot(&slots, &slotCount, &slotCapacity, slot);
                }
            }
        }
    }

    int patched = 0;
    for (size_t i = 0; i < slotCount; i++) {
        void **slot = slots[i];
        if (*slot == entry->replacement) {
            continue;
        }
        if (entry->original && *entry->original == NULL) {
            *entry->original = *slot;
        }
        if (MimicWritePointer(slot, entry->replacement)) {
            patched++;
        }
    }
    free(slots);
    return patched;
}

static void MimicRebindAddImageCallback(const struct mach_header *mh, intptr_t slide) {
    pthread_mutex_lock(&sRebindMutex);
    for (int i = 0; i < sRebindEntryCount; i++) {
        MimicApplyRebindEntryToImage(&sRebindEntries[i], mh, slide, NULL);
    }
    pthread_mutex_unlock(&sRebindMutex);
}

void MimicRebindSymbol(const char *name, void *replacement, void **original) {
    if (!name || !replacement) {
        return;
    }
    char fullName[160];
    if (name[0] == '_') {
        strlcpy(fullName, name, sizeof(fullName));
    } else {
        snprintf(fullName, sizeof(fullName), "_%s", name);
    }

    pthread_mutex_lock(&sRebindMutex);
    MimicRebindEntry *entry = NULL;
    for (int i = 0; i < sRebindEntryCount; i++) {
        if (strcmp(sRebindEntries[i].name, fullName) == 0) {
            entry = &sRebindEntries[i];
            break;
        }
    }
    if (!entry) {
        if (sRebindEntryCount >= MIMIC_MAX_REBINDS) {
            pthread_mutex_unlock(&sRebindMutex);
            NSLog(@"[Mimic] 重绑定条目已满, 忽略 %s", fullName);
            return;
        }
        entry = &sRebindEntries[sRebindEntryCount++];
        strlcpy(entry->name, fullName, sizeof(entry->name));
    }
    entry->replacement = replacement;
    entry->original = original;
    if (original && *original == NULL) {
        // dlsym 给的是真实实现 (对 dlopen 是 libdyld thunk),
        // 比惰性槽位里的 stub 地址更适合当 original 调用。
        void *resolved = dlsym(RTLD_DEFAULT, fullName + 1);
        if (resolved) {
            *original = resolved;
        }
    }
    BOOL needRegisterCallback = !sRebindCallbackRegistered;
    sRebindCallbackRegistered = YES;
    pthread_mutex_unlock(&sRebindMutex);

    if (needRegisterCallback) {
        // 注册时会立即对所有已加载镜像回调一次
        _dyld_register_func_for_add_image(MimicRebindAddImageCallback);
    }

    pthread_mutex_lock(&sRebindMutex);
    int totalPatched = 0;
    int chainedSkipped = 0;
    uint32_t imageCount = _dyld_image_count();
    for (uint32_t i = 0; i < imageCount; i++) {
        int result = MimicApplyRebindEntryToImage(entry, _dyld_get_image_header(i),
                                                  _dyld_get_image_vmaddr_slide(i),
                                                  _dyld_get_image_name(i));
        if (result < 0) {
            chainedSkipped++;
        } else {
            totalPatched += result;
        }
    }
    pthread_mutex_unlock(&sRebindMutex);

    NSLog(@"[Mimic] 重绑定 %s: 修补 %d 个槽位, 跳过 %d 个 chained-fixups 镜像",
          fullName, totalPatched, chainedSkipped);
}
