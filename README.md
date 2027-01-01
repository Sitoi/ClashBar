<div align="center">

<img src="./docs/public/clashbar-logo.png" width="220" alt="ClashBar Logo" />

# ClashBar

原生 macOS 菜单栏代理客户端，基于 `SwiftUI + AppKit`，由 `mihomo` 驱动。  
轻量、稳定，在菜单栏完成配置、节点、规则、连接与系统代理管理。 ✨

<p>
  <img alt="Platform" src="https://img.shields.io/badge/macOS-13%2B-111111?style=flat-square&logo=apple" />
  <img alt="Swift" src="https://img.shields.io/badge/Swift-6.2-F05138?style=flat-square&logo=swift" />
  <img alt="Build" src="https://img.shields.io/badge/Build-SwiftPM-0A84FF?style=flat-square" />
  <img alt="i18n" src="https://img.shields.io/badge/i18n-zh--Hans%20%7C%20en-34C759?style=flat-square" />
  <a href="https://github.com/Sitoi/ClashBar/releases" target="_blank" rel="noopener noreferrer">
    <img alt="Version" src="https://img.shields.io/github/v/release/Sitoi/ClashBar?style=flat-square&logo=github" />
  </a>
  <a href="https://github.com/Sitoi/ClashBar/stargazers" target="_blank" rel="noopener noreferrer">
    <img alt="Stars" src="https://img.shields.io/github/stars/Sitoi/ClashBar?style=flat-square&logo=github" />
  </a>
  <a href="https://github.com/Sitoi/ClashBar/issues" target="_blank" rel="noopener noreferrer">
    <img alt="Issues" src="https://img.shields.io/github/issues/Sitoi/ClashBar?style=flat-square&logo=github" />
  </a>
  <a href="https://github.com/Sitoi/ClashBar/pulls" target="_blank" rel="noopener noreferrer">
    <img alt="PRs" src="https://img.shields.io/github/issues-pr/Sitoi/ClashBar?style=flat-square&logo=github" />
  </a>
  <a href="https://github.com/Sitoi/ClashBar/network/members" target="_blank" rel="noopener noreferrer">
    <img alt="Forks" src="https://img.shields.io/github/forks/Sitoi/ClashBar?style=flat-square&logo=github" />
  </a>
  <a href="https://github.com/Sitoi/ClashBar/releases" target="_blank" rel="noopener noreferrer">
    <img alt="Downloads" src="https://img.shields.io/github/downloads/Sitoi/ClashBar/total?style=flat-square&logo=github" />
  </a>
  <a href="https://github.com/Sitoi/ClashBar/commits" target="_blank" rel="noopener noreferrer">
    <img alt="Commit Activity" src="https://img.shields.io/github/commit-activity/m/Sitoi/ClashBar?style=flat-square&logo=github" />
  </a>
  <a href="https://github.com/Sitoi/ClashBar/commits" target="_blank" rel="noopener noreferrer">
    <img alt="Last Commit" src="https://img.shields.io/github/last-commit/Sitoi/ClashBar?style=flat-square&logo=github" />
  </a>
  <a href="https://github.com/Sitoi/ClashBar/blob/main/LICENSE" target="_blank" rel="noopener noreferrer">
    <img alt="License" src="https://img.shields.io/github/license/Sitoi/ClashBar?style=flat-square" />
  </a>
</p>

<p>
  🌐 <a href="https://clashbar.sitoi.workers.dev"><strong>文档站</strong></a>
  ·
  📦 <a href="https://github.com/Sitoi/ClashBar/releases"><strong>Releases</strong></a>
  ·
  💬 <a href="https://t.me/clashbars"><strong>Telegram</strong></a>
</p>

</div>

<p>
  <img src="./docs/public/clashbar-black.png" width="49%" alt="ClashBar Dark" />
  <img src="./docs/public/clashbar-light.png" width="49%" alt="ClashBar Light" />
</p>

## ✨ 特点

- 🖥️ **[远程模式](./docs/content/docs/remote-machine.mdx)** 可在首次启动或设置中切换，管理远程 Mihomo 的节点、分流、连接、日志、代理端口和 TUN，无需本机内核
- 🪶 **轻量**：去掉 Core 约 3 MB 内
- 🧭 **菜单栏优先**：配置导入/更新、节点切换、延迟测试、规则与连接排障
- 🔐 **系统集成**：系统代理、开机启动
- 📊 **可观测**：实时流量、连接、内存、日志过滤
- 🌍 **中英双语**：简体中文 / English

### 📏 体积对比（仅供参考）

| 客户端                         |     体积 |
| ------------------------------ | -------: |
| ClashBar.app (No Core, arm64)  |  2.56 MB |
| ClashBar.app (No Core, x86_64) |  3.07 MB |
| ClashBar.app (No Core, Universal) | 5.53 MB |
| ClashMac.app                   |  75.2 MB |
| Clash Verge.app                | 128.4 MB |
| Clash Party.app                | 496.7 MB |

## 📦 安装

**要求：** macOS 13+ 🍎

```sh
brew tap Sitoi/tap
brew install --cask clashbar
```

或从 [Releases](https://github.com/Sitoi/ClashBar/releases) 下载 `.dmg`，将 `ClashBar.app` 拖入 `/Applications`。

Universal 通用版可在 Apple Silicon 和 Intel Mac 上原生运行。单架构版体积更小。首次安装建议选择内置内核版。

卸载：

```sh
brew uninstall --cask clashbar
# 同时清除数据
brew uninstall --zap --cask clashbar
```

> [!IMPORTANT]
>
> - ⚠️ 同一时间只让一个 mihomo / Clash 系客户端接管系统代理。
> - 📂 系统代理依赖打包后的 `.app`；请放到 `/Applications` 后再使用。
> - 🔑 第一次开启系统代理时输入管理员密码。helper 会装到系统目录，之后更新 app 不会让它失效。开机启动仍需在登录项中允许 ClashBar。
> - 🔄 系统代理开关异常时，在应用内重新打开一次；必要时 `Restart` 内核。若系统弹出后台项目提示，在登录项里允许该 helper。

## 🚀 快速上手

1. 🖱️ 点击菜单栏图标打开面板
2. 📥 在 Proxy 选择或导入配置
3. ▶️ `Start` / `Restart` 启动内核
4. 🎛️ 选择模式：`Rule` / `Global` / `Direct`
5. 📶 切换节点并测速，确认可用后再开系统代理

更多说明见文档站：📖 [快速开始](https://clashbar.sitoi.workers.dev/docs/quick-start) · [功能说明](https://clashbar.sitoi.workers.dev/docs/features) · [故障排查](https://clashbar.sitoi.workers.dev/docs/troubleshooting)

## 🗺️ 功能一览

| 页面           | 内容                                            |
| -------------- | ----------------------------------------------- |
| 🧭 Proxy       | 配置、模式、系统代理、节点切换、延迟与 Provider |
| 📚 Rules       | 规则统计、筛选、Provider 更新                   |
| 🌐 Connections | 连接过滤与关闭                                  |
| 🪵 Logs        | 级别过滤、关键词检索                            |
| ⚙️ System      | 语言、状态栏、端口、`allow-lan` / `ipv6` 等     |

📁 运行时数据目录：`~/Library/Application Support/clashbar`  
🧩 内置内核会复制到：`~/Library/Application Support/clashbar/core/mihomo`

## 🛠️ 开发构建

```sh
# 依赖：Xcode / Swift 6.2+、macOS 13+
make build                 # 产出 dist/ClashBar.app（默认不含 Core）
make build WITH_CORE=1     # 打包内置 mihomo
make dist WITH_CORE=1      # app + dmg
make universal             # 通用版，生成 *-universal-no-core.dmg
make universal WITH_CORE=1 # 通用版，生成 *-universal.dmg，内置双架构 mihomo
```

默认按体积优化发布版。工具链支持时，构建脚本会合并同一模块的 LLVM 输出，并启用实验性的 SwiftUI 类型擦除。可使用 `make build RELEASE_OPTIMIZE_FOR_SIZE=0` 恢复常规 Release 优化。上表的 ClashBar 数据来自 Swift 6.4.4 无内核构建，按签名后应用内的文件字节数合计，工具链不同可能有差异。

SwiftPM 不再复制 `Sources/ClashBar/Resources/bin`。离线打包可将对应架构的内核放在该目录下并命名为 `mihomo`，然后运行 `make build WITH_CORE=1 DOWNLOAD_MIHOMO=0`。离线构建通用版时，提供同时包含 arm64 和 x86_64 的 `mihomo`，运行 `make universal WITH_CORE=1 DOWNLOAD_MIHOMO=0`。预处理只写入 `dist/preprocess`，应用内仅保留一份 `Contents/Resources/bin/mihomo.gz`。

## 🙌 社区

- 🌐 文档：<https://clashbar.sitoi.workers.dev>
- 💬 Telegram：<https://t.me/clashbars>
- 🐛 Issue / PR：欢迎反馈与贡献

## 👥 贡献者

[![Contributors](https://contrib.rocks/image?repo=Sitoi/ClashBar)](https://github.com/Sitoi/ClashBar/graphs/contributors)

## 🙏 致谢

感谢 [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) 提供内核能力。
感谢 [Linux DO](https://linux.do/) 社区的支持与帮助 🙏

## ⭐ Star 趋势

[![Star History Chart](https://star-history.dera.page/svg?repos=Sitoi/ClashBar&type=date&legend=top-left)](https://star-history.dera.page/#Sitoi/ClashBar&type=date&legend=top-left)
