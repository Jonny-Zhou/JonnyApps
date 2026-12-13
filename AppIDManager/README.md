# App ID 管家

Jonny 的第一个自有 App：**App ID 额度管理 + IPA 体检**。

## 功能

- **App ID 管家**：记录每次签名注册（应用名、Bundle ID、扩展数、注册日期），占用数 = 1 + 扩展数，注册 7 天后到期释放。总览显示已用/剩余（上限默认 10，可改）、释放时间线、每条记录的倒计时；「模拟注册」可预演一个应用现在能不能装、不能的话等到何时。删除应用不会释放 App ID，界面里有明确提示。
- **IPA 体检**：从文件选择 IPA，本地解析（不联网）：应用名、Bundle ID、版本、最低 iOS、架构、扩展清单与各自 Bundle ID、App ID 消耗、签名团队与描述文件到期。可一键「记入 App ID 管家」。0.1.4 起提取应用图标（显示像素尺寸，可保存图标；只有 Assets.car 时提示未提取）。
- **APK 体检**（0.1.4 新增）：从文件选择 APK，本地解析 AndroidManifest（不联网）：应用名与图标、包名、版本与 versionCode、最低/目标/编译 Android 版本、CPU 架构（ABI）、硬件特性、权限清单（敏感权限标橙）、组件统计与对外暴露数、主入口、签名方案（v1/v2/v3/v4）与证书 SHA-256、安全标记（debuggable/明文 HTTP）。可复制文字摘要、保存图标。
- **设置**：App ID 上限、打开 AltStore Classic、清空记录。

数据只存本机 Documents（`registrations.json`），不联网。

## 构建与发布

- 工程：`AppIDManager.xcodeproj`（SwiftUI，iOS 17+，Bundle ID `com.jonny.appidmanager`，0.1.3 起更换，旧版需卸载重装）。
- 图标：1024 主图存于 `AppIDManager/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png`；构建时另生成各尺寸散装 PNG 并补齐 `CFBundleIconFiles`（LiveContainer 等容器按散装图标读取，只靠 Assets.car 会显示空白）。
- GitHub Actions（`.github/workflows/build-beta.yml`，xcode-27 构建机）：未签名归档 → ad-hoc 签名 → 校验 → IPA，发布到 `release` 分支。
- AltStore 源：`https://raw.githubusercontent.com/Jonny-Zhou/JonnyApps/release/apps.json`（源名「Jonny's Apps」，应用名「App ID 管家」）。
- App ID 消耗：1 个（无扩展）。
