# Microtype

macOS 语音输入法：按住 Shift 说话，松开识别，按空格把文本插入当前光标处。计划与验收标准见 [`doc/00_plan.md`](doc/00_plan.md)。

## 快速上手

```bash
scripts/build.sh          # 编译 Microtype.app（Debug，warnings as errors）
scripts/install-dev.sh    # 拷贝到 ~/Library/Input Methods/
```

1. 系统设置 → 键盘 → 输入法 → 编辑 → 添加 **Microtype**（列表不出现则注销重登）。
2. 切到 Microtype 输入源，按 `v` 打开配置窗口，填写 ASR / LLM 的 `base_url`、`model`、`api_key` 并点"测试"。
3. 在 Notes / 浏览器文本框 / Slack / VS Code / Terminal 中：按住 Shift 说话 → 松开 → 空格提交。

## 配置文件

位于 `~/Library/Application Support/Microtype/`：`general.toml`、`asr.toml`、`llm.toml`、`replacements.toml`、`debug.toml`。首次运行自动从应用内置默认值生成，之后只在设置窗口或手动编辑修改；保存后热重载。

## 开发与验证

本机没有完整 Xcode（只有 Command Line Tools），因此工程不使用 `.xcodeproj` / `xcodebuild`：`scripts/build.sh` 用 `swiftc` 直接编译，`TOMLKit` 已 vendored 到 `Vendor/TOMLKit` 并静态编译。测试使用自带的轻量测试收集器（见 `Tests/Support`）。

```bash
scripts/test.sh                    # 单元测试
scripts/selftest.sh config         # 配置校验
scripts/selftest.sh volume         # 音量闪避演练
scripts/selftest.sh asr|llm        # 真实接口连通（无 key 输出 SKIP）
scripts/selftest.sh flow           # 确定性全流程演练（假 ASR/LLM，用于日志断言）
scripts/logcheck.sh                # 统一日志事件序列
scripts/verify.sh [T编号]          # build + test + selftest + logcheck
scripts/package.sh                 # 生成 build/Microtype.dmg
```

人工验收（5 个应用 × 20 次口述记录表、基础行为检查、签名公证模板）见 [`scripts/acceptance.md`](scripts/acceptance.md)。

## 故障排查

- 输入法列表里没有 Microtype：确认已运行 `scripts/install-dev.sh`，然后注销重登。
- 长按 Shift 没反应：系统设置 → 隐私与安全性 → 输入监控，允许 Microtype；不授权会自动降级为"按一下开始/再按一下结束"。
- 识别失败：按 `v` 打开设置 → 调试页查看事件；必要时打开 `debug.toml` 的 `dump_http`，日志位于 `~/Library/Logs/Microtype`。
- 密码输入框（安全输入）中不会录音，面板会提示。
