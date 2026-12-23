# Microtype

macOS 语音输入法：按住 Shift 说话，松开识别，按空格把文本插入当前光标处。计划与验收标准见 [`doc/00_plan.md`](doc/00_plan.md)。

## 快速上手

```bash
scripts/build.sh          # 编译 Microtype.app（Debug，warnings as errors）
scripts/install-dev.sh    # 拷贝到 ~/Library/Input Methods/
```

1. 系统设置 → 键盘 → 输入法 → 编辑 → 添加 **Microtype**（在「简体中文」分类下；列表不出现则先关闭重开系统设置，或注销重登）。
2. 切到 Microtype 输入源，按 `v`（或点菜单栏输入法下拉列表里的「Microtype 设置…」）打开配置窗口，填写 ASR / LLM 的 `base_url`、`model`、`api_key` 并点"测试"；在「调试」页点「请求麦克风」「请求输入监控」完成授权（输入监控未授权时会自动打开系统设置对应面板，打开 Microtype 开关后切回设置窗口即自动刷新状态）。
3. 在 Notes / 浏览器文本框 / Slack / VS Code / Terminal 中：按住 Shift 说话 → 松开 → 空格提交。

预览面板出现在光标/插入点附近，是一个带细边框与浅阴影的圆角小窗：
- 第一行（麦克风图标、8 段音量条、右上角齿轮）在所有状态下都保留，不会在松开 Shift 后隐藏：点击麦克风图标切换音频输入源，点击齿轮打开设置。
- 录音中：正在输入的未优化文本无底色、末尾带 `_`；LLM 优化过的前缀用 `#7BF1A8` 绿色宽底线标出（文字行底部 2/5 高度，与音量条的绿色是同一个色值）；文本变长时小窗自动增高（最多 8 行）。
- LLM 调用方式在「设置 → LLM → LLM 使用方式」（`llm.toml` 的 `mode`）分三档，默认第二档：`off` 完全不使用 LLM（直接把 ASR 原文作为最终内容）；`final` 录音结束并完成最终识别后只调用一次 LLM 优化；`live` 维持录音期间频繁润色的策略。旧配置的 `enabled = false` 等价于 `off`。
- 第三档 `live` 的实时润色按"合并发送"工作：同一时间只允许一个 LLM 请求在飞行中，连续说话的内容会被合并，最多每 2 秒发一次（且至少新增 3 个有效字符）；每次请求都把**当前全部未提交的原始转写**一起送给 LLM，返回后整段更新之前的绿色优化内容，ASR 修改前文时旧高亮自动失效并在下一次请求中修正。
- 录音中按 `Space`：有已优化的绿色前缀就先只把该前缀插入文本框并继续录音；若 LLM 尚未完成或失败，则把当前全部原文整段插入并结束本次录音。
- 松开后：面板继续保留头部行与文本，润色完成后显示绿色宽底线，不显示"润色中"等中间状态；按 `Space` 提交润色文本、`Enter` 提交原文、`Esc` 取消（`Esc` 同时由全局事件监听兜底：即便目标 App 用菜单快捷键/取消按钮抢走了 Esc，或面板是错误提示，也始终能关闭面板；有辅助功能权限时会直接拦截 Esc 不再传给 App）。只要小窗还显示着，再次按下 Shift 就会复用这个小窗开始新的录音（松开 Shift 即停止录音）；上一次未提交的文本不会消失，旧润色结果作为无底色前缀保留，新说的内容追加在其后，实时/最终润色只处理新增部分并拼回前缀（识别或润色失败后再次按 Shift 同样保留已有文本与已出现的预览）。
- 面板定位与全屏：每次显示都取当前焦点文本框的光标位置，按 InputMethodKit `firstRect` → `attributes(forCharacterIndex:)` → 应用自带文本客户端 → Accessibility（AX 焦点元素选区/范围矩形）→ 鼠标位置依次回退；会拒绝退化矩形（如极窄/负高度、字段/视图整块 frame）与空字段索引 0 返回的左上角位置，并在插入点位于文本开头时用 AX 光标交叉校验；切换输入源或焦点窗口时刷新当前客户端，避免沿用旧窗口坐标。定位诊断写入 `~/Library/Logs/Microtype/caret.log`（含 `app=` 前台 App bundle id、原始查询值与最终 `source=`）。全屏 App 中面板以 `screenSaver` 层级 + `canJoinAllSpaces / canJoinAllApplications / fullScreenAuxiliary / stationary` 显示，不抢占焦点也不会退出全屏。

退出或再次打开设置：切到 Microtype 输入源，点菜单栏输入法下拉列表中的「Microtype 设置…」或「退出 Microtype」；也可在终端执行 `killall Microtype`。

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

- 输入法列表里没有 Microtype：
  - 确认 `~/Library/Input Methods/Microtype.app` 存在，且没有把旧副本放在 `/Library/Input Methods/`（两份同名会冲突；有则执行 `sudo rm -rf '/Library/Input Methods/Microtype.app'` 后重跑 `scripts/install-dev.sh`）。
  - 系统设置窗口会缓存输入源列表，安装后请关闭并重开「系统设置」；仍没有则注销重登。
  - bundle id 必须包含 `.inputmethod.` 段（当前为 `com.microtype.inputmethod.microtype`），否则 macOS 不会把应用登记为输入法。
- 长按 Shift 没反应：系统设置 → 隐私与安全性 → 输入监控，允许 Microtype；不授权会自动降级为"按一下开始/再按一下结束"。
  - 若「输入监控」列表里没有 Microtype：点列表左下角 `+`，按 `Cmd+Shift+G` 输入 `~/Library/Input Methods/Microtype.app` 添加后打开开关。
  - 若之前误点过拒绝、不再弹窗：终端执行 `tccutil reset ListenEvent com.microtype.inputmethod.microtype`，再切回 Microtype（或重开设置）点「请求输入监控」。
  - 授权后回到设置窗口，调试页会在应用重新激活时自动刷新为"已授权"并立即恢复长按检测；若仍显示未授权，退出并重新切换一次 Microtype 输入源。
  - 开发期 ad-hoc 重编译会改变签名，系统可能要求重新授权。
- 切到 Microtype 后按 Caps Lock 不能切回 ABC：
  - 需要同时满足两个条件：① `Info.plist` 声明 `TICapsLockLanguageSwitchCapable` 且字符集不含 `Latn`（当前版本已满足）；② 系统设置 → 键盘 → 输入法 → 编辑 中勾选"使用大写锁定键切换 ABC 输入法"。该开关对应 `com.apple.HIToolbox` 的 `AppleGlobalTextInputProperties.TextInputGlobalPropertyCapsLockKeyToSwitchInputSource = 1`，可用下面命令开启：
    ```bash
    defaults write com.apple.HIToolbox AppleGlobalTextInputProperties -dict-add TextInputGlobalPropertyCapsLockKeyToSwitchInputSource -bool true
    killall TextInputMenuAgent
    ```
  - 安装新版本或修改开关后，注销重登一次（让系统输入法守护进程重建映射），之后短按 Caps Lock 切到 ABC、长按锁定大写。
- 弹出"没有麦克风权限"且面板关不掉：说明当前不是以输入法身份激活却触发了录音（旧版本全局监听导致）。在输入法下拉列表里选「退出 Microtype」，或终端 `killall Microtype`；重新安装当前版本后，只有切到 Microtype 输入源时才会监听按键，按 `Esc` 或切走输入源即可关闭面板。麦克风权限在设置 → 调试页点「请求麦克风」授权。
- 没说话也会出现"没有没有没有没有"之类的文字：这是 Whisper 类 ASR 对静音音频的幻觉，不是内置测试音频。当前版本在本地按能量门限（`silence_db`）过滤静音：录音期间和松手后都不会把纯静音发给 ASR，只提示"没有识别到语音"。
- 输入法卡死、切换输入法迟缓或之后录音一直拿不到声音：录音相关的 CoreAudio/HAL 工作（输入单元创建、设备枚举、属性设置、启动停止/销毁）、音量闪避读写、WAV 组装与静音检测已全部移到专用后台串行队列，主线程只接收事件与 UI 更新；采集直接使用只开启输入总线的 HAL 输入单元（不走 AVAudioEngine 的默认输入+输出聚合设备），避开蓝牙耳机上的设备切换竞态；客户端格式按硬件输入总线回报的真实采样率/声道数设置（如 AirPods 输入的 24 kHz 单声道，而不是 HAL 默认的 44.1 kHz 双声道，否则 `AudioUnitRender` 会返回 `paramErr` 导致录到 0 字节，日志会记录 `audio_render_failed status=`）；若某次设备调用超过 4 秒仍无响应，会放弃该队列并自动换新队列，不会继续堵死后续录音（日志 `audio_capture_started` 记录实际使用的设备/采样率/声道，`audio_setup_timeout` 表示超时）。面板仅在内容/位置实际变化时重绘，电平按 8 段量化。事件 tap 被系统因超时禁用时会自动重新启用。若仍复现，执行 `sample Microtype 3 -file /tmp/mt.sample.txt` 并保留 `log show --last 2m --predicate 'subsystem == "com.microtype.ime"'` 输出。
- 面板位置离光标较远：日志会记录 `caret_rect` 与 `caret_source`（`imk_firstRect` / `imk_attributes` / `textclient` / `accessibility` / `mouse_fallback`）。若为 `mouse_fallback` 或位置有偏差，请把对应 `caret_source` 日志与 App 名称一起反馈。
- 识别失败：按 `v` 打开设置 → 调试页查看事件；必要时打开 `debug.toml` 的 `dump_http`，日志位于 `~/Library/Logs/Microtype`。
- 密码输入框（安全输入）中不会录音，面板会提示。
