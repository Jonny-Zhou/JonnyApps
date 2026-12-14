# MimicStore 可行性计划

> 状态：前置开发阶段（2026-12-14 立项）。本文记录架构取舍、成本与分期路线，随开发推进更新。
> MimicStore 是独立于 ZC 路线的新容器构想：以 TrollStore（巨魔商店）的应用管理形态为壳，以 LC/ZC 的客体运行底座为核。

## 1. 产品形态

打开 MimicStore，看到的是一个应用安装与管理面板（仿 TrollStore）：

- **应用列表**：已安装客体应用的图标、名称、版本、Bundle ID、安装来源与时间；点开是操作页：打开、关闭、卸载、打开数据文件夹、创建到桌面、模块（注入）管理。
- **源管理**：订阅 AltStore 格式软件源，浏览、搜索、下载、更新客体应用；也可从文件/链接导入 IPA。
- **安装即上桌面**：客体应用安装完成后，可一键为其创建 iOS 桌面图标，点开直达该客体应用，观感接近 App Store 安装。

### 与 TrollStore 的本质差异（必须说清）

TrollStore 靠 CoreTrust 漏洞把应用真注册进系统（真安装、真桌面图标、系统设置可见）。iOS 27.3 无可用 CoreTrust 绕过，**真安装做不到**。MimicStore 的近似路线：

- 客体应用仍运行在 MimicStore 容器内（LC 式客体运行时），系统层面只有一个 MimicStore 本体；
- 桌面图标是**快捷方式图标**（App Intents + 快捷指令生成），点开唤起 MimicStore 并直达客体应用。每个图标需经一次系统确认（快捷指令添加流程），这是 iOS 的硬限制，无绕过手段；
- 客体应用不出现在系统设置的应用列表里，卸载在 MimicStore 面板内完成。

## 2. 架构：复用谁、不用谁、新写什么

### 2.1 复用 LC 引擎（客体运行时）

LC 的客体运行底座是现成且经过真机验证的，MimicStore 直接以它为地基（移植代码、保留 AGPL 义务，见 §7）：

| LC 部件 | 作用 | MimicStore 用法 |
| --- | --- | --- |
| `LiveProcess` 扩展 | 以 NSExtension 形态承载客体进程，劫持 `UIApplicationMain`，经 extension context 接收目标应用信息 | 客体进程宿主；每个客体应用一个独立进程（与 LC 相同，天然支持多开与隔离） |
| `LCBootstrap` / `LiveContainerMain` | dyld 加载客体可执行文件、环境与路径重定向、guest hooks（文件/偏好/钥匙串隔离） | 客体启动管线 |
| `dyld_bypass_validation` + `litehook` | 绕过 dyld 库校验、函数钩子 | 客体加载与注入基础 |
| `TweakLoader` + Tweaks | 模块（dylib）注入、签名刷新 | 客体的模块管理（对应面板的「模块」操作） |
| ZSign（ZC 仓内嵌） | 用宿主证书给客体与模块签名 | 安装/更新时签名；与 ZC 共用同一套签名逻辑 |
| `LaunchAppExtension`（App Intents） | 动态列出客体应用，供快捷指令创建桌面图标 | 「创建到桌面」的实现载体（见 §4） |
| 源解析（`AltStoreSource` 模型） | AltStore 源 JSON 解析、版本比较、下载 | 源管理的数据层参考实现 |
| App Group 共享容器 | 宿主与扩展共享客体数据、索引 | 客体应用与数据文件夹的存放位置 |

### 2.2 借鉴 ZC（不搬桌面）

ZC 的主屏幕式桌面、小窗/分屏**不**进 MimicStore（形态是列表面板，不是桌面）。可借鉴的只有两点：

- 模块管理页的交互（开关、签名状态、日志入口）；
- 多任务窗口的经验仅在远期「多客体同屏」时才考虑，默认不做，保持面板专注。

### 2.3 新写部分

- **TrollStore 式面板 UI**：应用列表、详情操作页、安装进度、源管理页（SwiftUI）；
- **安装管线**：IPA 解包（ZIP/Compression）、Info.plist 与图标解析（含 Assets.car 图标提取，LC 已有现成做法可参考）、客体登记（元数据索引）、签名编排（调 ZSign）、失败回滚；
- **桌面图标编排**：安装后引导创建图标、图标与客体的绑定登记、卸载时提示清理；
- **更新检查**：按源比对客体版本，面板内提示更新。

### 2.4 进程与数据布局

```
App Group 共享容器/
  Apps/<uuid>/Payload/<App>.app      客体应用包（签名后）
  Apps/<uuid>/Data/                  客体数据（Documents/Library 映射目标）
  Apps/<uuid>/metadata.json          登记信息（名称/版本/BID/来源/时间）
  Tweaks/                            全局模块
  index.json                         客体索引（宿主与扩展共享读取）
```

宿主（面板）与 LiveProcess、LaunchAppExtension 三方经 App Group 共享索引与数据。客体数据文件夹经文件共享（`UIFileSharingEnabled`）在「文件」App 中可见，面板的「数据文件夹」即跳到该目录。

## 3. App ID 成本与签名模型

### 3.1 扩展清单与 App ID 账

免费 Apple ID 每周 10 个 App ID 配额下，每多一个扩展多占 1 个。MimicStore 目标配置：

| 部件 | App ID | 必要性 |
| --- | --- | --- |
| MimicStore 本体 | 1 | 必需 |
| LiveProcess（客体进程） | 1 | 必需（客体运行时核心） |
| LaunchAppExtension（桌面图标） | 1 | 核心卖点，必需 |
| ShareExtension（分享导入 IPA） | 1 | 可选（面板内文件选择可替代，远期再加） |
| LiveWidgetExtension（桌面小组件） | 1 | 不做（形态不符） |

**目标合计 3 个 App ID**（本体 + LiveProcess + LaunchAppExtension），与纯 LC（4）同级、少于 LC+SideStore 二合一（5）。客体应用全部跑在容器内，**不消耗新 App ID**——这是容器路线的核心优势，与 LC 相同。

原型期（0.1.0）只上本体 + LaunchAppExtension = **2 个 App ID**；LiveProcess 在第 2 期接入后变为 3 个。

### 3.2 签名与续期

- MimicStore 本体经 SideStore（或 AltStore）侧载，与 LC 相同：7 天续期一次，续期只刷本体与扩展的描述文件；
- 客体应用在安装时由 ZSign 用宿主证书签名（LC 同款做法），本体续期后客体签名随宿主证书链自动有效，**客体不单独续期**；
- 换账号/换团队重装本体时，App Group 随团队变化，客体数据需迁移——与 ZC 小号安装同理，重要数据别长期放在临时团队下（面板远期加数据导出/导入兜底）。

## 4. 桌面图标机制（创建到桌面）

### 4.1 机制

1. `LaunchAppExtension` 以 App Intents 暴露「打开应用」意图，参数是动态实体（客体应用列表来自 App Group 索引，含名称与图标）；
2. 用户在快捷指令中选 MimicStore 的「打开应用」→ 选客体应用 → 添加到主屏幕，图标与名称可自定义；
3. 点击图标 → 快捷指令唤起 MimicStore（URL scheme / 意图直达）→ MimicStore 拉起对应客体进程。

### 4.2 限制（iOS 硬限制，无绕过）

- **每个图标需用户手动走一次快捷指令添加流程**，App 无法静默往桌面放图标；面板的「创建到桌面」做的是把用户直达该流程（打开快捷指令并预选意图，若系统允许）并给出图文指引；
- 图标点击会先短暂经过快捷指令/MimicStore 再进客体，有一次跳转感（LC 同款体验）；
- 卸载客体后桌面图标不会自动消失，面板需提示用户手动删除（远期可用图标登记做失效检测提示）。

### 4.3 原型期实现程度

0.1.0 已包含 LaunchAppExtension 目标：意图与动态实体完整，读 App Group 索引列出已安装客体；面板「创建到桌面」给出指引并尝试打开快捷指令。客体进程未接通前，点图标只会打开 MimicStore 并定位到该应用（第 2 期接通后直达客体）。

## 5. 分期路线

| 期 | 目标 | 交付物 | 状态 |
| --- | --- | --- | --- |
| 0 期 · 原型 | 面板形态成立：列表/导入/卸载/数据文件夹/源浏览下载/桌面图标意图 | 0.1.0 IPA（本体 + LaunchAppExtension） | 已发布 |
| 1 期 · 客体运行时 | 接入 LiveProcess + LCBootstrap + ZSign：客体真能打开、关闭、多开隔离 | 0.2.x | 0.2.0 已实现（LiveProcess 独立进程 + 场景托管、SecCodeSigner 签名、按安装来源刷新证书、免 JIT 诊断、签名日志与启动复检；模块注入为 dlopen 基础版，TweakLoader 级 substrate 兼容留待 2 期），待真机验收 |
| 2 期 · 模块与签名 | TweakLoader 注入、模块开关、签名自动刷新（吸取 ZC TweakLoader 更新后手动签的教训：启动预签 + 强制重签 + 日志） | 0.3.x | 待开发 |
| 3 期 · 更新与打磨 | 源内更新检查、桌面图标引导打磨、数据导出/导入、图标失效提示 | 0.4.x | 待开发 |
| 4 期 · 可选 | ShareExtension 导入、客体小组件、内置 SideStore 续期（评估 App ID 与复杂度后决定） | — | 评估中 |

## 6. 风险与未知

- **客体兼容性**：LC 底座对客体的兼容面（加密应用、特定框架依赖、JIT 需求）直接决定 MimicStore 的可用面；需逐个真机验证，加密应用需解密 IPA，与 LC 相同；
- **Assets.car 图标提取**：仅有 Assets.car 的客体图标需解析 car 文件（LC 有现成路径），原型期先支持散装 PNG 图标，car 提取在 1 期补；
- **App Group 与侧载签名**：SideStore/AltStore 对 App Group 的重写（团队后缀）需真机验证三方共享是否稳定，LC 已验证同模式可行，风险低；
- **快捷指令直达**：从面板一键跳到「添加图标」流程的系统入口有限，原型期以指引为主，1 期再评估深链方案；
- **上游同步**：LC 底座移植后与 vaeann 上游的同步策略（跟随 LC fork 的 6 小时同步经验，MimicStore 只跟进引擎层修复，不跟 UI）；
- **AGPL 合规**：LC/ZC 均为 AGPL，MimicStore 移植其代码须同协议开源（本仓公开，满足）。

## 7. 与现有项目的关系

- LC、ZC 继续各自独立演进，MimicStore 不回流改动它们；引擎层修复在 LC 验证后再同步进 MimicStore；
- MimicStore 构建走 JonnyApps 的 GitHub Actions（xcode-27），产物进「Jonny's Apps」源（`release` 分支）与 App ID 管家并列；
- 版本号：0.x 原型期，客体运行时接通后进 1.0。
