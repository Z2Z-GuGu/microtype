# Microtype

[English](README.md) · [更新日志](CHANGELOG.md) · [MIT 许可证](LICENSE)

一款 macOS 语音输入法。按住 Shift 说话，松开后识别，按空格将文本插入光标处。

## 为什么还需要一款语音输入法

大多数语音输入工具（Typees、OpenTypeless、TypeNo、Totype）属于辅助应用：常驻菜单栏或后台运行，监听全局快捷键，再通过模拟按键、剪贴板粘贴或辅助功能 API 将文字写入当前输入框。这种方式可行，但依赖辅助功能授权、合成的键盘事件、剪贴板暂存与恢复，以及目标应用在恰当时机重新获得焦点。

Microtype 不是辅助应用，而是系统输入法（`IMKInputController`）。它被选为输入源后，系统将按键事件交给它，当前文本框通过 `NSTextInputClient.insertText(_:replacementRange:)` 接收最终文本，与键盘直接输入字符的路径一致。

| 对比项 | Microtype | 辅助应用方案（Typees、OpenTypeless 等） |
|---|---|---|
| 文本写入方式 | 输入法协议（`insertText`） | 辅助功能 API、模拟按键，或剪贴板 + ⌘V |
| 剪贴板 | 不使用 | 经常占用，部分实现会恢复原内容 |
| 焦点 | 保留在目标文本框；面板不会成为 key window | 可能需要切回目标应用 |
| 权限 | 输入监控用于长按检测；辅助功能为可选项（光标定位与 Esc 兜底） | 写入文本通常需要辅助功能权限 |
| 生效范围 | Microtype 为当前输入源时 | 任意应用中通过全局快捷键触发 |
| 支持对象 | 支持 macOS 输入法的文本客户端：AppKit 控件、Chromium/Electron 文本框、终端与编辑器 | 系统允许辅助工具控制的应用 |

代价是需要额外切换输入源：口述时切换到 Microtype，结束后切回常用输入法。在系统设置中启用“使用大写锁定键切换 ABC 输入法”后，短按 Caps Lock 即可完成切换。

由于 Microtype 本身是输入法，按键处理集中在同一处。预览面板不会抢占焦点，因此不会扰动光标位置，在全屏应用中也能正常显示。限制是：切换到其他输入源时，Microtype 不会工作。

## 使用方法

- 按住 Shift 达 250 ms 开始录音，光标旁出现预览面板。在达到阈值前按下其他键会取消长按判定，因此 Shift+A 仍可正常输入大写 A。即使录音已经开始（或处于识别、润色阶段），按下可打印字符也会取消本次听写并让该字符正常输入，所以稍慢的 Shift+字母仍会得到大写字母。按住 Shift 同时滚动滚轮（浏览器、表格中常用于横向滚动）同样会取消听写，不会弹出或保留语音面板。
- 松开 Shift 开始识别。按 Space 插入润色后的文本，Enter 插入 ASR 原文，Esc 取消。Esc 另有全局事件监听兜底，在自定义了 Esc 快捷键的应用中以及错误提示面板上同样有效。
- 面板在各状态下均保留一行头部，包含麦克风图标（切换输入设备）、8 段音量条与设置齿轮。文本超过 8 行时面板自动增高。润色后的文本带 `#7BF1A8` 宽底线，未优化文本末尾显示 `_`。
- 面板仍显示时，可再次按住 Shift 继续录音，已有文本会保留，不会被覆盖。
- 录音期间系统输出音量平滑降至 20%，结束后恢复。本地会过滤纯静音，不会将静音发送至 ASR。
- 可通过预览面板上的设置齿轮，或输入法菜单中的“Microtype 设置…”打开设置窗口；“退出 Microtype”位于同一菜单。

### LLM 调用档位

设置 → LLM → LLM 使用方式（对应 `llm.toml` 的 `mode`）：

- `off`：不使用 LLM，直接提交 ASR 原文。
- `final`：松开 Shift 且最终识别结果返回后，调用一次 LLM 优化。默认档位。
- `live`：录音期间持续润色。请求经过合并与节流：同一时间最多一个请求进行中，约每 2 秒最多发送一次，且至少新增 3 个有效字符；每次请求都包含当前全部未提交的原始转写。

ASR 与 LLM 均使用 OpenAI 兼容接口，只需填写 `base_url`、`model` 与 `api_key`。不内置服务商列表，不提供账号系统，也不经过中转代理。

## 极简设计

Microtype 在实现与行为上都保持克制，仅保留输入法所需的功能。

- 单一原生 Swift/AppKit 应用，不引入 Electron、Tauri、WebView、Python 运行时或内置语音模型。
- 配置由 `~/Library/Application Support/Microtype/` 下的五个 TOML 文件组成：`general.toml`、`asr.toml`、`llm.toml`、`replacements.toml` 与 `debug.toml`。可手动编辑，也可在设置窗口中修改；保存后自动重新加载。
- 无账号、无历史记录、无遥测。音频仅在本次请求期间驻留内存，请求结束后即丢弃。
- 替换规则支持字面量与正则表达式，在 LLM 前后两个阶段执行。润色风格提供 `natural`、`concise`、`formal` 与 `custom`，并可选择翻译为目标语言。

## 编译与安装

需要 macOS 13 或更高版本以及 Command Line Tools，无需 Xcode 工程。

```bash
git clone https://github.com/Z2Z-GuGu/microtype.git
cd microtype
scripts/build.sh          # 生成 build/Microtype.app
scripts/install-dev.sh    # 拷贝到 ~/Library/Input Methods/
```

1. 打开系统设置 → 键盘 → 输入法 → 编辑 → `+`，添加 **Microtype**（位于“简体中文”分类下）。若列表未显示，请关闭并重新打开系统设置，或注销后重新登录。
2. 切换到 Microtype 输入源，从输入法菜单打开设置，填写 ASR 与 LLM 配置，并通过“测试”按钮验证。
3. 在“调试”页请求麦克风与输入监控权限。若输入监控列表中没有 Microtype，点击 `+` 添加 `~/Library/Input Methods/Microtype.app`。返回设置窗口后，权限状态会自动刷新。
4. 按住 Shift 说话，松开后按空格提交。

`scripts/package.sh` 用于生成 `build/Microtype.dmg`。当前开发版本使用 ad-hoc 签名，尚未配置公证分发。

## 常见问题

- **输入法列表中找不到 Microtype。** 确认应用位于 `~/Library/Input Methods/Microtype.app`，且 `/Library/Input Methods/` 下不存在同名旧副本。系统设置会缓存输入源列表，请重新打开系统设置或注销后重新登录。
- **按住 Shift 无反应。** 请检查输入监控权限。若此前拒绝过授权提示，请执行 `tccutil reset ListenEvent com.microtype.inputmethod.microtype`，然后切回 Microtype 并重新请求权限。未授予该权限时，Microtype 会降级为“按一下开始、再按一下结束”的触发方式。
- **Caps Lock 无法切回 ABC。** 请在输入法设置中勾选“使用大写锁定键切换 ABC 输入法”，然后注销并重新登录一次。
- **诊断信息。** 日志位于 `~/Library/Logs/Microtype/`（含 `caret.log`）；统一日志命令：`log show --last 2m --predicate 'subsystem == "com.microtype.ime"'`。

## 开发方式

Microtype 完全由编码 agent 开发。作者未修改源代码；从首次提交到最近一次修复，所有代码改动均由 agent 完成。作者负责确定需求、日常使用并反馈问题。

实现计划见 [`doc/00_plan.md`](doc/00_plan.md)，人工验收清单见 [`scripts/acceptance.md`](scripts/acceptance.md)。

## 许可证

本项目基于 [MIT License](LICENSE) 开源。

## 文档

- [English README](README.md)
- [更新日志](CHANGELOG.md)
- [第三方声明](THIRD_PARTY_NOTICES.md)
