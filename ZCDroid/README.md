# ZC Droid

ZC Droid 是 zContainer 的安卓转译核心：只取 Husk 的 translation core，让 APK 在 ZC 窗口里经转译运行。Husk 的桌面、商店、QEMU 模拟层和 PS4 层不进入 ZC Droid。

## 形态

- 核心以最小客体包形态存在，像一张身份证：ZC 靠它识别窗口、启动核心进程；它不上桌面、不占桌面位置。
- APK 的安装、更新、卸载走 ZC 原有路线，和 IPA 一样；ZC Droid 只负责转译运行，不接管 APK 管理。
- ZC 设置中提供安卓核心开关。装 APK 时若未安装核心，ZC 提示安装；卸载核心后不再提示核心更新，再启用时下载最新核心。

## 目录

- `core/`：核心包发布区与更新清单。ZC 读取 `core/version.json` 检查核心版本。
- `patches/`：框架缺口与兼容优化补丁。每个补丁保留根源、影响面和测试方法。
- `NOTICE.md`：上游署名与许可说明。
- `LICENSE-HUSK-GPL-2.0.txt`：Husk 上游 GPL-2.0 许可文本。

## 版本规则

- 核心使用独立版本号，不跟随 ZC 本体版本。首个可发布核心从 `1.0.0` 起。
- 兼容补丁和框架优化按轮次递增：小修复递增 patch，新增能力或较大兼容面变化递增 minor。
- `core/version.json` 的 `latest` 指向当前最新核心；未发布前 `status` 为 `not-released`，`latest` 为 `null`。

## 更新通道

- 清单地址：`https://raw.githubusercontent.com/Jonny-Zhou/Source/main/ZCDroid/core/version.json`
- 核心更新走整包覆盖：ZC 拉取新版核心包后经自己的安装管线覆盖安装，保留 ZC 侧的 APK 数据。
- 核心包二进制放 GitHub Releases，`core/releases/` 只放发布索引与说明，避免把大文件塞进 git 历史。

## 当前状态

结构与清单骨架已建立，核心尚未构建发布。第一批补丁见 `patches/`。
