# CodexQuotaBar

一个原生 macOS 菜单栏应用，使用本机 Codex CLI 的登录状态显示：

- 菜单栏内上下显示 5 小时和一周的剩余额度
- 顶部 5 小时窗口会显示距离下一次重置的动态倒计时（例如 `3h`、`12m`）
- Codex 剩余用量百分比
- 距离重置还有多久
- 精确的本地重置时间
- 任务运行时播放 5 秒循环绿色小草动画（芽生长、叶片飘走、根茎淡出）；无任务时保持静态的完整小草
- 可在“状态图标”中切换绿色小草、蓝紫云朵 Codex 表情或任务灯泡；灯泡模式会移到左侧作为主指示器
- 选择任务灯泡后，在左侧主图标位置显示任务状态：工作中仅灯泡主体以透明度柔和淡入淡出、灯座保持稳定；完成但未查看常亮、无任务显示明亮的空心钨丝灯
- 通过本机 Codex 事件日志补充桌面端实时任务状态，避免独立状态栏进程漏掉正在运行的任务
- 账户返回的所有用量窗口（例如 5 小时、每周）

应用默认每 1 分钟刷新，打开菜单时也会立即刷新，同时响应 Codex 的实时用量更新通知。任务状态只增量读取新增事件，避免反复扫描大型日志库。单击状态栏区域会打开 Codex 界面，右键单击才会打开用量菜单。它不会读取、复制或保存账号密钥。

如果本地 Codex 服务或网络短暂异常，插件会自动重连并继续刷新；已有的最后一次有效额度会保留，不会因为一次失败请求就清空显示。

首次运行时会自动注册为 macOS 登录项，因此之后登录电脑、再启动 Codex 时无需手动运行。可在菜单中的“登录时启动”随时关闭。

## 编辑图形

`Resources/CodexQuotaBar-Editable.svg` 是可编辑的设计源文件，包含云朵、两种眼睛、任务灯泡和额度文字的分组。`Resources/CodexQuotaBar-UserReference.svg` 是你提供的 86×22 原始参考稿。可以直接拖入 Figma 或 Inkscape，调整形状和间距后重新导出 SVG，再交给开发代码转换回状态栏动画。

Figma 操作：新建设计文件 → 将 SVG 拖入画布 → 在图层面板选择 `face-*`、`task-lamp-idle` 或 `quota-labels` 分组 → 编辑节点或移动位置 → 右键“复制/粘贴为 → 复制为 SVG”，或在右侧导出为 SVG。

关键帧稿位于 `Resources/Keyframes/CodexQuotaBar-Keyframes.svg`，其中按组提供 `face-idle-open`、`face-idle-blink`、`face-working-focus`、`lamp-idle`、`sprout-emerge`、`sprout-full`、`sprout-drift` 和 `sprout-root-fade`，便于分别调整形状后回传。

分享用的卡片式介绍图是 `Resources/CodexQuotaBar-IntroCard.png`；它采用竖版 3:4 构图，只聚焦小草指示器，以及最重要的额度、重置、任务状态和操作信息。卡片的可编辑矢量源仍保留在 `Resources/CodexQuotaBar-IntroCard.svg`。

当前状态栏实际使用的灯泡也单独导出了：`Resources/Keyframes/CodexQuotaBar-Lamp-Off.svg` 是无任务时的空心灯泡，`Resources/Keyframes/CodexQuotaBar-Lamp-Lit.svg` 是任务完成/工作时的填充灯泡。两份 SVG 都不包含圆角背景，灯泡顶部的轮廓是一个完整圆弧，直接拖入 Figma 即可编辑。

## 使用

打开 `dist/CodexQuotaBar.app`。应用只显示在菜单栏，不显示在 Dock。

如果菜单显示“找不到 Codex CLI”，请先确认终端里能运行 `codex` 且已经登录。也可以在启动应用前通过 `CODEX_CLI_PATH` 指定 Codex CLI 的完整路径。

## 构建与测试

```sh
./test.sh
./build.sh
```

构建只需要 Apple Command Line Tools，不需要完整 Xcode。
