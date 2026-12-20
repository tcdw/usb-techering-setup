---
name: tuu-agent-doc-create
description: "Set up a minimal Coding Agent entry point for a repository: a short root AGENTS.md (what the repo is and how to verify a change) and, when the project keeps devlogs, an empty agent-doc/devlogs/. Rules go into lints, types, tests or hooks instead of prose. Use when asked to bootstrap AGENTS.md or agent docs, onboard an agent to a codebase, or when someone wants to add rules or topic docs for agents. 适用于为项目建立最小的 AGENTS.md 入口；想给 Agent 加规则或主题文档时，先把规则写成检查。"
---

# Create Agent Docs（最小骨架）

只搭一个最小入口：根 `AGENTS.md` 说清这是什么仓库、改完怎么验证。其余交给源码和检查。

## 为什么只搭这么小

- 每个会话都会读到的，只有自动注入的根文件。按需读取的主题文档在隔离的消融评测里一次都没被打开，删掉之后结果也没有变差。
- 复述源码的文档每次改动都要同步，漏一次就会悄悄过时，反过来把 Agent 带偏；检查过时会直接失败，逼人当场修。
- 所以：能从源码读出来的不写；能检查的写成检查；检查抓不到、又确实让 Agent 犯过错的判断，才在根文件里写一行。

## 产出

```text
repo/
├── AGENTS.md            # 一段简介 + 验证命令，十行以内
└── agent-doc/devlogs/   # 可选：项目写 devlog 时才建，放一个 .gitkeep
```

`AGENTS.md` 模板，语言跟随仓库主要文档语言：

```markdown
# Repository Guidelines

<一两句：这个仓库是什么、运行在哪里、主要技术栈。>

验证：<lint 命令>、<类型检查命令>、受影响的测试（跨模块改动跑完整测试）。
```

`AGENTS.md` 是 Claude Code、Codex、Gemini CLI、opencode 等共同读取的入口，保持工具中立。

## 工作流

1. 只读调查：README、包清单与 scripts、CI 实际执行的命令、lint / format / 类型检查配置。验证命令以 CI 为准，不要臆造。
2. 按模板写 `AGENTS.md`。写进去的命令都必须真实存在，能安全运行的先跑一次。
3. 项目采用 devlog 流程时建 `agent-doc/devlogs/.gitkeep`；拿不准就问用户一次。
4. 自检：`AGENTS.md` 在十行左右；每个命令、路径都存在；没有目录树、依赖版本、模块清单、字段表或路由表这类复述。

## 有人想给 Agent 加规则或文档时

逐条判断：

| 内容 | 处理 |
| --- | --- |
| 复述源码、类型、配置、目录结构或命令清单 | 不写，Agent 需要时去读源码 |
| 能机械检查的约束：禁用的 API、目录与命名、依赖方向、ID 精度、写死的未来时间、链接可达…… | 写成 lint、类型、测试、hook 或 CI 检查；例外写成带理由的白名单 |
| 检查抓不到的判断：取舍、安全底线背后的意图 | 底线先尽量写成测试；剩下的在 `AGENTS.md` 写一行，最好有它防住过真实错误的证据 |

- 规则的理由写在检查旁边：测试注释、白名单条目的理由。理由跟着代码一起改，不会单独过时。
- 不新建 `architecture.md`、`configuration.md` 这类主题文档，已有的也不扩写。想证明一段文字值得留下，就做对照：去掉它，看 Agent 的结果有没有变差。
- 仓库已经有大量 Agent 文档时，本 skill 不负责搬迁或删减。把「哪些在复述源码、哪些能写成检查」作为建议报告给用户，按授权另做；文档里的事实错误交给 `tuu-agent-doc-antirot`。
