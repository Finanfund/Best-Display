# Best Display

在 macOS 菜单栏里单独开关显示器，按屏幕选择 HiDPI 分辨率和刷新率。

**[下载 Best Display 1.1.1 · Apple Silicon](https://github.com/Finanfund/Best-Display/releases/download/v1.1.1/Best-Display-1.1.1-macOS-arm64.zip)**　·　[版本说明与校验值](https://github.com/Finanfund/Best-Display/releases/tag/v1.1.1)

<p align="center">
  <img src="Dark.png" width="49%" alt="深色模式下分别调整外接显示器和内建显示屏">
  <img src="Light.png" width="49%" alt="浅色模式下的分辨率与刷新率菜单">
</p>

## 安装

1. 在搭载 Apple 芯片的 Mac 上下载并解压 ZIP。预编译版本面向 macOS 13 及以上，未逐一验证所有系统版本。
2. 将 **Best Display.app** 拖入“应用程序”，双击打开。应用只在菜单栏显示，点击双显示器图标即可操作。
3. 这个版本采用本地临时签名，未经 Apple 公证。若 macOS 提示无法验证开发者，请先核对下载来源和校验值，再参考 [Apple 的打开指引](https://support.apple.com/zh-cn/102445)。也可以自行编译。

## 使用

<img align="right" src="Restore.png" width="42%" alt="关闭内屏后的 15 秒还原倒计时">

**单屏开关**　连接外屏后，可以关闭内屏并保持开盖。开关停用的是桌面输出，外屏是否进入待机取决于硬件。最后一块可用屏幕受保护。镜像组需先解除镜像。

**HiDPI 与刷新率**　左侧菜单按分辨率列出可选刷新率。右侧可单独调整当前模式的刷新率。“系统自动”表示没有固定数值。可用模式由系统、显示器和连接方式决定。

**自动还原**　切换后，面板固定在菜单栏下方。可在面板中点“保留”或“还原”。按 Esc 或等待 15 秒会尝试还原。点击桌面、其他应用、× 或菜单栏图标即可收起面板，倒计时仍会继续。

**拔线保护**　应用运行且电脑开盖时，拔掉最后一台活动外屏会触发内屏恢复。失败后会重试。若显示异常，可退出应用、重新接入外屏或重新登录。

<br clear="right">

截图由应用界面使用示例显示器数据渲染。实际外观会随系统设置变化。

## 兼容性

单屏开关和标为“扩展”的 HiDPI 选项依赖动态加载的非公开接口，系统升级后可能失效。某些扩展模式可能黑屏或被系统拒绝。应用不安装驱动，不写入显示器覆盖文件。配置仅在应用运行期间生效。拔线恢复已做模拟测试，仍请在自己的硬件上验证。

## 从源码构建

需要 Swift 编译器和 macOS 26 或更新的 SDK，无第三方依赖。解压源码后，在项目目录运行以下命令。

```sh
bash build.sh
open "Best Display.app"
```

`bash build.sh test` 运行模式枚举、配置预检、面板渲染与恢复模拟。预检会取消配置，不提交实际切屏。构建缓存和测试预览保存在本地 `.local/` 下，预览可能含有本机显示器名称。

[Core Graphics](https://developer.apple.com/documentation/coregraphics/core-graphics-functions) · [SwiftUI Liquid Glass](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views) · [显示模式接口参考](https://github.com/jakehilborn/displayplacer/blob/master/src/DisplayPlacer.c)
