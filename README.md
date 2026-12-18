# CodexQuotaBar

一个轻量原生 macOS 菜单栏应用，通过本机 **Codex CLI** 的登录状态实时显示 Codex 剩余额度、重置倒计时与任务状态。

![Codex 任务状态预览](Resources/CodexQuotaBar-StatusPreview.svg)

> 如果你同时使用 **Google Antigravity**，也可以查看合并版状态栏工具：[AIQuotaBar](https://github.com/R0llingGravity/AIQuotaBar)（在同一状态栏项内左右并排显示 Codex 与 Antigravity 额度）。

## 功能亮点

- 菜单栏内上下两行显示 5 小时和一周的剩余额度及动态重置倒计时（例如 `3h 87%`、`6d 90%`）
- 内置三种状态图标，可在右键「状态图标」菜单中切换：
  - 小草动画：任务运行时播放 5 秒循环生长动画（芽生长、叶片飘走、根茎淡出），完成未查看时绿色常亮，无任务时黑白灰静态
  - Codex 表情：蓝紫云朵在工作时左右巡视，空闲时偶尔眨眼
  - 任务灯泡：工作中灯泡柔和呼吸淡入淡出（灯座保持稳定），完成未查看时常亮，无任务时为空心钨丝灯
- 结合本机 Codex 事件日志增量读取桌面端实时任务状态，避免反复扫描大型日志库
- 默认每 1 分钟自动刷新（可在菜单中切换 1 / 5 / 15 / 30 分钟），打开菜单时立即刷新并响应实时用量更新通知
- 左键单击状态栏直接打开 Codex 桌面端并清除已完成提醒，右键（或 `Control` + 左键）打开详细用量菜单（含进度条、精确本地重置时间及全部用量窗口）
- 本地服务或网络短暂异常时自动重连并保留上次有效额度，不会清空显示
- 首次运行自动尝试注册为 macOS 登录项，可在菜单「登录时启动」随时开关

## 环境要求

- macOS 13.0+（当前预编译包面向 Apple Silicon `arm64`）
- 本机已安装并登录 [Codex CLI](https://github.com/openai/codex)（终端可运行 `codex`）

## 安装使用

### 方式一：直接下载 Release

1. 前往 [Releases](https://github.com/R0llingGravity/CodexQuotaBar/releases) 下载 `CodexQuotaBar-v1.0.0-macos-arm64.zip` 并解压。
2. 将 `CodexQuotaBar.app` 拖入 `/Applications` 或 `~/Applications`。
3. 由于发布包采用本地自签名（未经 Apple Developer ID 公证），首次运行若遇到 macOS 拦截提示，可执行一次去隔离属性命令后再打开：

```sh
xattr -dr com.apple.quarantine ~/Applications/CodexQuotaBar.app
open ~/Applications/CodexQuotaBar.app
```

（若放在 `/Applications`，请将路径替换为 `/Applications/CodexQuotaBar.app`。）

如果菜单提示「找不到 Codex CLI」，请先确认终端能运行 `codex` 并已完成登录，或在启动前通过环境变量 `CODEX_CLI_PATH` 指定完整路径。

### 方式二：从源码本地构建

构建仅需 Apple Command Line Tools，不需要完整 Xcode：

```sh
git clone https://github.com/R0llingGravity/CodexQuotaBar.git
cd CodexQuotaBar
./test.sh
./build.sh
```

构建产物位于 `dist/CodexQuotaBar.app`。应用仅驻留菜单栏，不显示在 Dock。

## 图形与设计源文件

仓库 `Resources/` 中保留了可编辑矢量源文件，方便二次定制图标与动画：

- `Resources/CodexQuotaBar-Editable.svg`：包含云朵、两种眼睛、任务灯泡和额度文字分组的可编辑矢量源
- `Resources/CodexQuotaBar-UserReference.svg`：86×22 状态栏排版参考稿
- `Resources/Keyframes/`：各关键帧矢量稿（`CodexQuotaBar-Keyframes.svg`、`CodexQuotaBar-Lamp-Off.svg`、`CodexQuotaBar-Lamp-Lit.svg` 等）
- `Resources/CodexQuotaBar-IntroCard.png` / `Resources/CodexQuotaBar-IntroCard.svg`：3:4 竖版介绍卡片图及其矢量源文件

## 隐私与免责声明

- 本工具仅调用本机官方 `codex app-server --stdio` 与只读本地事件日志，不会读取、复制、上传或保存任何账号密钥。
- 本项目为非官方个人开源工具，与 OpenAI 无任何官方隶属或背书关系；相关名称与标识归各自权利人所有。

## License

[MIT](LICENSE)
