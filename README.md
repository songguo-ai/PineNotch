# 松果灵动岛 · PineNotch

[中文](README.md) | [English](README_EN.md)

面向 macOS（Apple Silicon 刘海屏 & 外接屏）的超轻量 120Hz 原生多 AI Agent 灵动岛指挥塔。把 **Claude Code**、**OpenAI Codex**、**Google Antigravity** 与 **Orca** 的实时进度、审批提问、额度水位与快捷回复，全都收进屏幕顶部的灵动岛里。

> 纯本地运行 · 零云端中转 · 不上传任何对话与凭证 · MIT 开源协议

### v1.1 新增：松鼠挂件（PinePet）

一只倒挂在刘海黑边下的像素小松鼠，抱着自己的松果陪你干活：

- **有事等你拍板**：它会跑到橙色铃铛下面拍铃提醒，铃铛真的会晃；你一展开面板，它就乖乖不催了。
- **任务跑完了**：绿色气泡弹一下，它冲过去摘下奖励松果，抱着啃三口，最后鼓着腮帮子满足收尾。
- **能陪你玩**：拽它的松果会和你拔河，戳它会脚滑，鼠标快速扫过会吓得缩进刘海再偷偷探头，光标在下面慢慢晃它会追着伸爪。
- **不挡事**：默认 1:1 紧凑尺寸，鼠标只有正好压在松鼠或松果上时才会被接住，其余地方照常点穿；不想玩可切成「只看不点」或一键关掉。关掉挂件后，挂件本身不再耗电（灵动岛监听 AI 会话的基础开销仍在，与挂件无关）。
- 在 **设置 → 松鼠挂件** 里可以调尺寸、切互动方式，并一键试看「拔河 / 脚滑 / 缩树洞 / 拍橙铃 / 摘果庆功」。

---

## 方式一：丢给你的 AI Agent 自动安装（推荐）

直接复制下面这段话，发给 **Claude Code / Codex / Cursor / Antigravity** 即可全自动下载、安装并启动：

```text
请帮我安装并启动开源 macOS 应用松果灵动岛（PineNotch）：
1. 运行官方一键安装脚本：curl -fsSL https://raw.githubusercontent.com/songguo-ai/PineNotch/main/scripts/install.sh | bash
2. 如果当前网络无法直接拉取 GitHub Releases，请克隆 https://github.com/songguo-ai/PineNotch.git 后运行 ./scripts/install.sh --from-source 完成本地编译安装。
3. 安装到 /Applications/PineNotch.app 并自动清理 quarantine 属性后启动，把安装结果告诉我。
```

---

## 方式二：终端一行命令安装

```bash
curl -fsSL https://raw.githubusercontent.com/songguo-ai/PineNotch/main/scripts/install.sh | bash
```

- 默认优先从 [GitHub Releases](https://github.com/songguo-ai/PineNotch/releases) 下载预编译安装包到 `/Applications/PineNotch.app` 并自动清理隔离属性。
- 若想从本地源码编译安装，可追加 `--from-source` 参数：

```bash
git clone https://github.com/songguo-ai/PineNotch.git
cd PineNotch
./scripts/install.sh --from-source
```

---

## 方式三：非程序员零门槛下载安装（Releases 图形包）

不懂命令行也没关系，像装普通 Mac 软件一样 3 步搞定：

1. 打开 [Releases 页面](https://github.com/songguo-ai/PineNotch/releases/latest)，下载最新 **`PineNotch-v1.1.4-macOS.dmg`**（或 `.zip`）。
2. 双击打开 `.dmg`，把 **`PineNotch.app`** 拖进右侧 **`Applications（应用程序）`** 文件夹。
3. 在「应用程序」或聚焦搜索中打开 **松果灵动岛（PineNotch）**，顶部刘海区域即会出现灵动岛。

### 首次打开提示「无法验证开发者」或「已损坏」怎么办？

本软件为免费开源项目，目前使用本地自签名（未购买 Apple 年度公证证书），macOS 首次拦截属于正常安全机制，任选下面一种方式 10 秒放行：

- **图形界面（无需敲命令）**：先点「取消 / 好」，然后打开 **系统设置 → 隐私与安全性**，滑到底部点击 **「仍要打开」** 即可。
- **终端一行放行**：打开「终端」App，粘贴回车后重新双击打开：

```bash
xattr -cr /Applications/PineNotch.app
```

---

## 核心特性

- **120Hz 原生液态灵动岛**：贴合物理刘海无缝展开，支持外接高分屏「跟随主屏」模式、全屏看视频自动隐藏、空闲态 CPU `< 1%`。
- **四色语义轻通知与单卡直回**：后台 AI 跑完、等你拍板或执行报错时，先在刘海横向轻弹 2 秒不遮挡工作区；点开单卡即可直接看核心结论、打字或贴图回车发送、一键跳转原会话窗口。
- **三层智能摘要引擎**：无需切窗翻几千字长回复，单卡首屏自动提炼「本轮总结 + 待你选择」，支持一键展开全文。
- **多端实时审批与提问闭环**：通过本地 Unix Socket（`~/.pinenotch/hook.sock`）即时承接 Claude Code / Codex / Antigravity 工具审批与选择题，支持全局快捷键（默认 `⌘⇧Space`）快捷键快速回复。
- **上下文水位与多厂商额度雷达**：实时监控当前会话上下文占用（支持一键发 `/compact`、生成交接摘要或带摘要开新会话），同屏查看 Claude / Codex / Antigravity 额度余量与消耗速率预测。
- **文件暂存架 + 剪贴板速回 + 演示脱敏模式**：拖文件/截图进刘海即可暂存或直接喂给指定会话；内置一键「演示 / 隐私脱敏模式」，录屏分享时自动替换真实项目名、路径与账号，交互仍 100% 真实可用。
- **离桌手机推送**：锁屏或键鼠空闲超阈值时，可选通过飞书 Webhook / Bark / Telegram 通知你 AI 已跑完或等你审批（默认只推事件类型，详情需手动开启）。
- **松鼠挂件（v1.1）**：刘海下倒挂的像素松鼠，等你拍板时拍铃、任务完成时摘果庆功，可拔河可逗玩；空白处鼠标照常点穿，空闲时自动降帧，关闭后零占用。

---

## 系统要求、支持清单与隐私承诺

| 项目 | 说明 |
| --- | --- |
| **系统版本** | macOS 14.0 (Sonoma) 及以上 |
| **芯片架构** | Apple Silicon (`arm64`，Release 预编译产物)；Intel Mac 可通过 `--from-source` 本地源码编译 |
| **支持的 AI Agent** | **Claude Code**、**OpenAI Codex**（CLI / Desktop）、**Google Antigravity**、**Orca** |
| **所需系统权限** | 1. **零权限即可运行**：本地会话监测、额度展示、暂存架、Orca 零切窗直发开箱即用。<br>2. **辅助功能权限（可选）**：仅在你希望从灵动岛向独立桌面客户端（Claude / Codex / Antigravity 原生窗口）直接发送回复、自动切到 Orca 多标签页或 Bot 内指定聊天，或自动读取 Antigravity 设置页配额时按需授予。 |
| **隐私说明** | 默认纯本地运行，不收集遥测。配置、缓存与本地 Hook Socket 存放在 `~/.pinenotch/`（独立 Bundle ID：`ai.songguo.pinenotch`）。本软件的全部外发网络请求仅包含以下三类：<br>1. **轻量版本检查（默认开启，可随时关闭）**：启动或系统唤醒后每 24 小时最多向 `api.github.com` 查询一次最新 Release 版本号（仅附带应用版本号与 ETag，不携带任何用户、对话、路径或设备标识，绝不自动下载或静默覆盖；可在设置「版本与更新」中随时关闭）。<br>2. **官方额度查询（仅检测到本机凭据时直连）**：检测到本机已登录 Claude Code / Codex 凭据时，直接使用你本人的只读凭据向 Anthropic / OpenAI 官方接口查询账号剩余额度，不经过任何第三方中转。<br>3. **离桌手机推送（默认关闭，需手动开启）**：默认只发送「任务完成 / 等待审批 / 等待回答」这类事件类型，不带任务标题、命令或题目；只有你在设置里打开「推送附带任务详情」后，这些内容才会发到你配置的飞书 / Bark / Telegram。推送地址与密钥的存放位置：带 Apple 开发者签名的正式版存进 macOS 钥匙串；开源自编译 / 自签版存进只有当前用户能读写的 `~/.pinenotch/credentials.json`（权限 `0600`，目录 `0700`，跟随 `PINENOTCH_HOME`），这样升级时不会反复弹系统密码框。两种方式都不会写进明文偏好配置（UserDefaults）。 |

---

## 进阶推荐：4 行全局 `.md` 收尾规范（让直回体验更稳）

PineNotch 内置三层摘要引擎，即使模型按自由格式回复也会自动提炼首屏结论。如果你想让长回复的「总结 + 编号选项」**100% 确定性直达首屏**、直接在灵动岛敲 `1` 或 `2` 回车推进，可以把下面 4 行规则加到你的主力 Agent 全局说明文件中（`~/.claude/CLAUDE.md`、`~/.codex/AGENTS.md` 或 `~/.gemini/config/GEMINI.md`）：

```markdown
# 长回复与待选择收尾规范（PineNotch 适配）

- **触发条件**：仅当本轮回复正文较长（>200 字）或存在需要用户确认/拍板/选择的事项时生效；简短问答严禁画蛇添足。
- **收尾格式（固定置于回复最末尾，其后不追加注脚）**：
  - `**本轮总结**：` 1～2 句说清最终结果或核心结论（≤80 字）；
  - `**待你选择**：`（按需）按编号 `1. …（推荐）` / `2. …` 列出 2～4 行可选项，方便在灵动岛直接回复序号执行。
```

---

## 开发者构建与发版

```bash
# 运行全部单元测试
swift test

# 构建 Release .app / .dmg / .zip 与 SHA256SUMS.txt（输出到 dist/）
./scripts/package-release.sh

# 运行隐私与品牌脱敏自检（覆盖源码与编译产物二进制）
./scripts/audit-privacy.sh
```

更多演进计划见 [ROADMAP.md](ROADMAP.md)，开源许可见 [LICENSE](LICENSE)（MIT）。
