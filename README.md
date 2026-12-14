# JonnyApps

Jonny 的自有 App 集合。一个仓库，多个 App，各自独立工程、独立构建、独立发版。

## App 列表

| App | 状态 | 说明 |
| --- | --- | --- |
| App ID 管家 | 已发布 0.1.8 | App ID 额度管理 + IPA 体检（`AppIDManager/`）；源「Jonny's Apps」：https://raw.githubusercontent.com/Jonny-Zhou/JonnyApps/release/apps.json |
| MimicStore | 原型 0.1.0 | 仿巨魔商店的应用安装与管理面板（`MimicStore/`，见其 PLAN.md） |
| Jonny3 | 预留 | 待开发 |

## 约定

- 每个 App 一个顶层文件夹，内含自己的工程、构建配置和说明。
- 构建走 GitHub Actions，产物通过 AltStore 订阅源分发。
- 提交信息用简短中文，写清这次改了什么。
