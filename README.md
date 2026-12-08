# LimitRing

LimitRing 把 AI 订阅的剩余额度放进 Mac 菜单栏。双环分别显示短周期和长周期的额度，展开可以看到各服务的重置时间。iPhone 客户端和 WidgetKit 小组件可以显示已同步的额度快照。

[下载 macOS 开源版](https://github.com/waohqc/LimitRing-Client/releases/latest) · [iPhone 版 App Store](https://apps.apple.com/hk/app/limitring-ai-%E9%A1%8D%E5%BA%A6%E7%9B%A3%E6%8E%A7/id6826870139) · [官网](https://guozhiyanji.cn/limitring/) · [隐私政策](https://guozhiyanji.cn/limitring/privacy)

iPhone 版暂未在中国大陆区 App Store 提供下载。

## 界面预览

### Mac

Mac 菜单栏可以用双环或进度条显示剩余额度。下图使用同一组演示数据，方便对照两种样式。

| 双环与百分比 | 进度条与百分比 |
| --- | --- |
| ![双环样式显示 Claude、Codex 和 Gemini 的剩余额度](docs/screenshots/menu-rings.png) | ![相同额度切换为进度条样式](docs/screenshots/menu-bars.png) |

打开「演示模式」可以查看每个服务的额度窗口、重置时间和 Token 用量。点击截图可查看原图。

<a href="docs/screenshots/quota-window.png"><img src="docs/screenshots/quota-window.png" width="640" alt="LimitRing 演示窗口，展示 Claude 和 Codex 的 5 小时及每周额度"></a>

### iPhone

订阅 LimitRing Pro 后，可以在 iPhone 和小组件上查看 Mac 同步的额度。

| 额度总览 | 主屏与锁屏小组件 | 额度与用量详情 |
| --- | --- | --- |
| [![iPhone 额度总览显示从 Mac 同步的各服务剩余额度和重置时间](docs/screenshots/iphone-overview.jpg)](docs/screenshots/iphone-overview.jpg) | [![主屏和锁屏小组件以圆环及百分比显示剩余额度](docs/screenshots/iphone-widgets.jpg)](docs/screenshots/iphone-widgets.jpg) | [![深色模式下的额度窗口、重置倒计时和 Token 用量明细](docs/screenshots/iphone-usage.jpg)](docs/screenshots/iphone-usage.jpg) |

## 从源码运行

Mac 客户端支持 macOS 15 及以上，iPhone 客户端支持 iOS 17 及以上。使用包含 Swift 6 工具链的 Xcode 打开仓库中的工程。

```sh
open LimitRing.xcodeproj
```

| Xcode Scheme | 用途 |
| --- | --- |
| `LimitRingDirect` | Mac 直装版与桌面小组件 |
| `LimitRing` | 沙盒化的 Mac App Store 客户端与桌面小组件 |
| `LimitRingMobile` | iPhone 客户端与小组件，可用 iOS 模拟器运行 |

在 Mac 的菜单栏面板点击「演示模式」即可用示例数据查看额度界面。也可以在仓库根目录运行单元测试，或跳过签名检查 Mac 直装版能否编译。

```sh
swift test
xcodebuild -project LimitRing.xcodeproj -scheme LimitRingDirect \
  -configuration Debug -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

工程配置源文件是 `project.yml`。修改 target 或文件清单后，可用 XcodeGen 的 `xcodegen generate` 重新生成工程。

## 额度与登录

Mac 支持 Claude Code、Codex、Gemini CLI、Grok CLI、Antigravity 和手动条目。Claude 自动接入使用 Claude Code 登录信息。Gemini CLI 的访问令牌过期时，请先在 CLI 中刷新登录。各提供商返回的额度窗口可能不同。

官方应用继续使用「通过 Apple 登录」同步设备。Apple 登录的客户端流程位于 `Shared/WebAppleSignIn.swift`，服务端负责验证身份、建立会话和校验订阅。查看 Mac 本地额度或使用演示模式无需登录 LimitRing。

自行签名和分发时，请为主应用和小组件配置自己的开发团队、Bundle ID、App Group 及钥匙串访问组，并同步更新 `project.yml`、授权文件和 `Shared/SyncStore.swift`。要接入自己的账户服务，还需配置 Apple Services ID、回调地址和后端地址。官方安装包由合肥飞思凡特科技有限公司签名，可在官网或本仓库的 Releases 下载。

## 源码与许可

`Sources/LimitRing` 包含 Mac 客户端，`iOS` 包含 iPhone 客户端，`Shared` 和 `Widget` 包含共享模型、账户接口及小组件。这个公开仓库从 macOS 直装版 1.0.4 整理而来。

LimitRing 原创客户端代码采用 [MIT 许可证](LICENSE)。LimitRing 品牌和各服务商的名称、商标及标识归各自权利人所有。接口调研参考了 [CodexBar](https://github.com/steipete/CodexBar)，Antigravity 标识来自其[官方网站](https://antigravity.google/)。
