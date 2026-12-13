# Trae Token Tracker

汇总本机多个 AI 编码 Agent 的 Token 用量与花费：Trae（积分）、Codex、Claude 统一进一个看板，支持按今天 / 近 7 天 / 近 30 天 / 全部切换，附带模型级成本、缓存命中率与请求日志。

## 功能

- 顶部时间切换：今天 / 近 7 天 / 近 30 天 / 全部，最右侧可选自定义起止日期
- 每个时间段都给出总 Token、总请求、总成本（USD）、Trae 积分、缓存命中率
- GitHub 风格热力图：五档着色、悬停提示、点击查看单日明细（按 Agent / 按模型）
- 模型汇总：按模型拆分 Token、请求、成本、积分与占比
- 请求日志：Trae 接口 / Codex 会话 / Claude 转录，按 Agent 筛选、分页、跟随所选时间段
- 定价：内置官方价格表；未收录的新模型按名称档位（opus / sonnet / haiku / astra / terra / sol …）或默认档估算并标「估算」；可在看板里点「定价」自助改价
- 更新：增量解析（只重读变化的会话文件，一次采集约 1.5 秒），有新写入即采集；看板每 5 秒检查版本并就地替换数据，不重载页面
- 两种入口：Trae 右侧栏 + 状态栏扩展；桌面悬浮窗 / Edge 独立看板

## 目录结构

```
.
├─ run.ps1                  # 采集 + 聚合 + 生成 data.json / index.html
├─ providers/
│  ├─ request_logs.ps1      # 会话日志解析、模型定价、解析缓存
│  ├─ ccswitch.ps1          # cc-switch 历史账本
│  ├─ codex_threads.ps1     # Codex 线程库（线程级累计）
│  ├─ trae.ps1              # 从 05#points tracker 读取 Trae 积分
│  └─ sqlite.ps1            # 纯 PowerShell 读取 sqlite 的兜底实现
├─ template.html            # 看板模板
├─ prices.json              # 可编辑的模型价格表
├─ dashboard-server.ps1     # 本地看板服务（127.0.0.1:17891）
├─ open-dashboard.ps1       # 用 Edge 应用窗口打开看板
├─ TokenTrackerWidget.ps1   # 桌面悬浮窗（置顶小胶囊 + 悬停明细）
├─ install-widget.ps1       # 桌面 / 开机启动快捷方式
├─ install-task.ps1         # 注册每日计划任务
├─ install-extension.ps1    # 安装 Trae 扩展
└─ extension/
   ├─ package.json          # 扩展清单（右侧栏视图、状态栏、命令）
   ├─ extension.js          # 扩展主体（自动增量采集、数据热推送）
   └─ media/
      ├─ template.html      # 看板模板副本
      └─ icon.svg
```

运行后会生成 `data.json`、`index.html`、`logs/` 与 `ui.json`，均已在 `.gitignore` 中排除。

## 环境要求

- Windows 10/11 + PowerShell 5.1（系统自带，无需第三方依赖）
- 可选数据源：`cc-switch`、Codex（`~/.codex`）、Claude Code（`~/.claude`）
- Trae 积分部分来自 [trae-points-tracker](https://github.com/kipmaze/trae-points-tracker) 生成的 `data.json`

## 快速开始

1. 克隆或下载本仓库到任意目录。
2. 首次全量采集：

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\run.ps1 -FullRebuild
   ```

3. 注册每日兜底任务（可加 `-RunNow` 立即跑一次）：

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install-task.ps1 -RunNow
   ```

4. 安装 Trae 扩展（会记录仓库路径，克隆位置随意）：

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install-extension.ps1
   ```

   然后在 Trae 中执行「开发人员: 重新加载窗口」。

5. 桌面悬浮窗 / 独立看板：

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install-widget.ps1
   ```

## 定价与自定义价格

- 价格单位为 **美元 / 100 万 token**：`inp` 输入、`out` 输出、`cr` 缓存读、`cc` 缓存写。
- 匹配顺序：`prices.json` 的 `models` 精确命中 → 前缀匹配 → `families` 档位词 → `default` 默认档，后两者会在界面标「估算」。
- 出现新模型时，直接在看板「模型汇总」右侧点「定价」填四个单价保存即可，会写回 `prices.json` 并自动重算；也可以手动编辑该文件。
- 价格表变化会让解析缓存失效，下一次采集会全量重算一次。

## 数据与隐私

- 默认只读本机文件：`~/.codex/sessions`、`~/.claude/projects`、`~/.cc-switch/cc-switch.db`、`~/.codex/state_5.sqlite`，以及 Trae 积分看板的 `data.json`。
- **一个例外**：Trae 积分的兜底接口。当 points tracker 的 `data.json` 缺失或读取失败时，`providers/trae.ps1` 会从本机 `%APPDATA%\Trae CN\User\globalStorage\storage.json` 取出 Trae 登录态，用其中的 token 向 `https://api.trae.cn/trae/api/v1/pay/query_user_usage_group_by_session` 发起**只读**查询，以拿到按会话聚合的积分与金额。
  - 该请求只携带登录 token 和时间范围 / 分页参数，不上传会话内容、日志或已采集的统计数据；返回结果只写入本机的 `data.json`。
  - 想完全离线：保证 points tracker 的 `data.json` 可用（或用 `-Trae05Data` 指向它），代码就不会走接口。
- 除上述兜底查询外不访问网络，不写入任何第三方服务。
- 仓库不包含个人用量数据、日志、界面配置与打包产物。

## 已知限制

- Trae 的 Token / 积分依赖 points tracker 汇总，没有 05 时该列显示为 0。
- **0 不等于没花费**：Trae 相关数字来自 points tracker 的 `data.json` 或上面提到的兜底接口。两者都拿不到数据（未安装 05、未登录 Trae、接口返回空）时会显示 0，这只表示「没取到数据」；接口报错时看板顶部会出现数据源异常提示，接口返回空则不会报错，需要自己留意。
- cc-switch、Codex 线程库、Claude 转录均为本地非公开数据格式，客户端升级后可能需要适配。
- 未收录模型的成本是估算值，精确账单请以官方后台为准。

## 许可证

[MIT](LICENSE)
