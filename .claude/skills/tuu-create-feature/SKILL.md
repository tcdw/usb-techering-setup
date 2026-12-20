---
name: tuu-create-feature
description: tuuject 系列项目通用的 git worktree 开发工作流，覆盖三件事：一是开始任何新 feature 开发前的强制前置步骤——先确定集成分支（项目 AGENTS.md 指定的，否则远端有 develop 用 develop，没有就用远端默认分支），从远端拉取最新代码，再在 ../<仓库文件夹名>.worktrees/feature/<feature 分支名> 建好工作树并切过去干活；二是实现需求时做完后的交付——验证、界面改动附改前改后截图或 QA 录屏、git commit、写 devlog、git push、用 gh 开 PR；三是 review、修改、合并 PR——无论是本仓库分支还是外部贡献者 fork 的 PR，都在 ../<仓库文件夹名>.worktrees/review/pr-<N> 检出审阅，fork PR 先审执行面再装依赖跑测试，合并锁定 review 过的 head。验证命令、提交与 PR 约定以所在项目的 AGENTS.md 为准。用于 push 前的所有代码改动、修 bug、写测试、改文档；只要用户要求「开个 feature」「新开一个改动」「实现 xxx」「先拉最新 develop」「建 worktree」「review / 看看 PR #N」「合并这个 PR」「处理外部贡献」，或要动仓库里任何非只读文件，就先用这个 skill，即使用户没提 worktree 也要用。只读调查、跑测试、纯问答，以及已经位于 feature worktree 内的继续开发不需要。
---

# Worktree 工作流：Feature 开工、交付与 PR Review

本文件的步骤是**新 feature 开工**；如果任务是实现一个需求，做完后接着走[实现需求：做完即交付](#实现需求做完即交付)，一直到开出 PR。review、修改或合并 PR（本仓库分支与外部 fork 都算）读 [references/review-pr.md](references/review-pr.md)，它沿用这里的路径约定、集成分支与查重规则。改动涉及界面时，截图与录屏怎么做读 [references/ui-acceptance.md](references/ui-acceptance.md)。

## 项目约定从哪来

这是 tuuject 各项目共用的流程骨架。项目自己的事实以**仓库根的 AGENTS.md**（及它链接的文档）为准，与本文件冲突时听项目的：

- 集成分支（feature 从哪开、PR 合回哪）。
- 装依赖、lint、类型检查、测试、e2e、文档构建等验证命令。
- 提交信息格式、不入库的文件、PR 说明必须列出的条目。
- 是否写 devlog、写在哪。
- 界面截图 / 录屏的脚本命令、场景文件与产物目录，PR 里贴图的方式（例如上传图片用的 CLI 或 MCP server）。
- 允许不开 worktree、直接在集成分支提交的例外。

AGENTS.md 没写的按本文件的默认做法；默认做法也套不上时停下来问，不要凭通用习惯猜。

## 为什么

主目录 `~/Projects/<repo>` 是长期存在的基线 checkout；多个 feature 在同一个 checkout 上轮流切分支会互相踩脏、切分支丢状态。所以**每个 feature 一个独立 worktree**，每个被 review 的 PR 也一个，主目录不动：

```text
~/Projects/<repo>                                  # 主 checkout
~/Projects/<repo>.worktrees/feature/<feature 名>
~/Projects/<repo>.worktrees/review/pr-51           # PR review，detached 在 PR head
```

新 feature 必须基于远端集成分支的最新提交 `origin/$BASE`，而不是本地可能落后的同名分支，避免一开始就落后、合并时才炸。

## 不适用

- 只读调查、跑测试、看代码、纯问答：不动文件，不开 worktree。（review PR 虽然不改文件，但要检出 PR 的代码，走 review 流程。）
- 当前已经在某个 feature worktree 里开发（`git worktree list` 的输出中有当前分支）：那是本 skill 的产物，直接继续；做完仍走「实现需求：做完即交付」。需要 `$BASE` 时重跑一次 `start-feature.ts`，`reused` 的结果里有。
- 一次性的 hotfix、rebase、清理分支、发布准备：不属于「新 feature 开工」。

## 脚本

`scripts/` 下是零依赖的 TypeScript，用 Node 24+ 直接执行：`node <本 skill 目录>/scripts/<脚本>.ts`。在仓库的任意 checkout（主目录或任一 worktree）里运行都行。

- stdout 是一个 JSON 结果，进度和命令输出在 stderr。`warnings` 的每一条都要转告用户。
- `"ok": false` 时按 `message` 停下来报告，不要换成手写的 git 命令绕过去。退出码 1 表示被拦下，2 表示参数错误。
- AGENTS.md 规定了集成分支、安装命令或合并方式时，分别用 `--base <分支>`、`--install "<命令>"`、`--method <方式>` 传进去。
- 结果里的 `mainCheckout` 就是下文的 `$REPO`，它的文件夹名是 `$NAME`；`base` 就是集成分支 `$BASE`。

| 脚本 | 用途 |
| --- | --- |
| `start-feature.ts <feature 名>` | 建或复用 feature worktree，见下面的步骤 |
| `review-checkout.ts <N>` | 把 PR 检出到 review worktree，见 [references/review-pr.md](references/review-pr.md) |
| `exec-surface.ts <N>` | 收集 fork PR 对执行面（依赖、脚本、CI、agent 配置等）的改动，供装依赖前审阅 |
| `install-deps.ts [目录]` | 按锁文件装依赖，锁文件不许被改写 |
| `merge-pr.ts <N>` | 合并前检查，加 `--execute` 才合并 |
| `review-cleanup.ts <N>` | PR 合并或关闭后清理 review worktree |

## 步骤

### 1. 定 feature 名

feature 名从用户的任务描述归纳（kebab-case，例如 `edit-active-time-in-admin-panel`）；用户已给名字就用用户的。`feature/` 前缀由脚本统一加，传进去时带不带都行。名字还没定就问一句。

### 2. 建 worktree

```bash
node <本 skill 目录>/scripts/start-feature.ts <feature 名>
```

脚本定出 `$BASE`（`--base` 优先；否则远端有 `develop` 用 `develop`，再否则用远端默认分支），查重之后 fetch，从 `origin/$BASE` 在 `../<仓库文件夹名>.worktrees/feature/<feature 名>` 建分支和 worktree（新分支不跟踪 `origin/$BASE`），再装依赖。`$BASE` 之外的长期分支（例如只接收发布合并的 `main`）不在上面开 feature，也不当 PR 的 base。按结果处理：

- `status: "created"`：建好了。`warnings` 里有「本地 `$BASE` 比 origin 多 N 个提交」时，明确告诉用户这些提交不在新 worktree 里。
- `status: "reused"`：这个 feature 的 worktree 已经存在。开发中反复触发本 skill 是正常的，直接去那里继续，不要动它的现有状态。
- 目录被占、分支已在别处签出、本地或远端已有同名分支：报告冲突，让用户决定沿用还是换名字。不删目录、不 `--force`，也不自己换个名字硬建。
- fetch 或远端探测失败：整个流程中止并报告，不要拿本地分支开工。
- 装依赖失败：worktree 已经建好，先把依赖修好；不装依赖就跑测试会得到假失败。

### 3. 切过去

`cd` 到结果里的 `worktree`。之后所有编辑、测试、提交都在这个 worktree 里进行，**不要碰主目录 checkout 的工作区**。

### 4. 汇报后继续

告诉用户：worktree 路径、分支名、`$BASE`、base commit（`baseCommit`）和 `warnings`，然后直接开始用户的 feature 工作，不要停下来等确认。需求涉及界面时，动界面代码之前先按 [references/ui-acceptance.md](references/ui-acceptance.md) 拍好改前截图：worktree 此刻正是 `origin/$BASE`，过后再补拍就得另建 baseline worktree。

## 实现需求：做完即交付

用户要的是「实现某个需求」（新功能、修 bug、按 PRD 落地等，产出要合回 `$BASE`）时，worktree 只是开头：改完后按下面的顺序一路走到开 PR。「实现 xxx」这句话本身就授权了本节的 commit、push 与开 PR，不必逐步再问；**合并 PR 不在授权内**，仍等用户明确说。

不走本节：试验或探索性改动、用户说了先别提交、[例外情况](#例外情况)里可以直接在 `$BASE` 上做的改动，以及 PR review（按 [references/review-pr.md](references/review-pr.md)）。

### 1. 验证

按 AGENTS.md 的验证要求跑（常见于「Testing Guidelines」「Build, Test, and Development Commands」「Commit & Pull Request Guidelines」这几节，以及它链接的 verification 类文档），包括它按改动范围追加的项（例如动了前端就跑 e2e、动了文档站就跑文档构建）。AGENTS.md 没写时至少跑：`git diff --check`、`package.json` scripts 里的 lint 与类型检查、受影响的测试；跨模块改动跑完整测试。

行为变了而项目有 `agent-doc/` 之类的 agent 文档时，同步对应主题文档。失败先修；修不好就停在这里报告，不要带着失败往下提交。

### 2. 界面改动：截图与录屏

改动涉及用户看得见、摸得到的界面（页面、组件、样式、文案、交互流程等）时，按 [references/ui-acceptance.md](references/ui-acceptance.md) 准备验收材料：静态外观给同场景的改前改后截图，交互改动派 QA subagent 录屏；截图与录屏脚本在项目里维护、复用，没有就新建并登记到 AGENTS.md。人要确认的是界面看起来和用起来的样子，**不要用文字描述代替截图和录屏**。QA 发现问题，修完回到第 1 步。不涉及界面就跳过。

### 3. 提交代码

- 只 `git add` 本次改动的路径，不用 `git add -A`；`.gitignore` 与 AGENTS.md 列出的本地数据、密钥、数据库、媒体缓存、备份不入库。
- 提交信息按 AGENTS.md；没写就跟随 `git log --oneline -20` 的风格。结尾带当前会话要求的 commit attribution。
- 依赖有变化时锁文件一起提交。

一个需求通常一个代码提交；明显独立的几块可以拆开（例如新建的截图 / 录屏脚本），devlog 仍只写一篇。

### 4. 对齐最新集成分支

`git fetch origin "$BASE"`；`origin/$BASE` 有新提交就 `git rebase "origin/$BASE"`，然后重跑受影响的验证。冲突拿不准怎么解就停下报告。这一步必须在写 devlog 之前：devlog 记录的是最终提交 hash，rebase 会改掉它。

### 5. 写 devlog

项目有 devlog 约定（AGENTS.md 提到，或仓库里已有 `agent-doc/devlogs/`）时，用 `tuu-write-devlog` skill 写 `<devlog 目录>/<YYYYMMDD>-<feature 名>.md`（日期取当天），记录背景、主要变更、验证结果（含未执行的检查）与第 3 步的提交 hash，单独提交为 `docs: add <改动简述> devlog`。没装 `tuu-write-devlog` 时照该目录已有 devlog 的结构手写。不回改旧 devlog。

项目没有 devlog 约定就跳过本步，汇报时说一句。

### 6. Push

```bash
git push -u origin "feature/<name>"
```

只有分支此前推送过、且第 4 步 rebase 过时，才用 `--force-with-lease` 推这个 feature 分支；其他被拒的情况（远端有别人的提交等）报告给用户，不要 `--force`。任何情况都不直接推 `$BASE` 或发布分支。

### 7. 开 PR

有界面改动时，先按 [references/ui-acceptance.md](references/ui-acceptance.md) 的「贴进 PR 说明」处理截图：用户或 AGENTS.md 指定了上传工具，就先上传、拿到外链再写正文。

先查重：`gh pr list --head "feature/<name>" --state open`。已有 PR 就只靠 push 更新，必要时 `gh pr edit` 补充说明，不再新开。否则把正文写进 scratchpad 文件再创建：

```bash
gh pr create --base "$BASE" --head "feature/<name>" --title "<代码提交标题>" --body-file <scratchpad>/pr-body.md
```

正文的语言和结构沿用仓库最近合并的 PR（`gh pr list --state merged --limit 3` 后 `gh pr view <N>`），并满足 AGENTS.md 对 PR 说明的要求。仓库还没有先例时，默认用中文和这个结构：

```markdown
## 行为变化

## 影响面

（配置、数据库、公开 API、发布产物等，按项目实际列；没有就写「无」）

## 验证

（实际跑过的命令与结果；最后一行写「未执行：……」，如真实环境验收）

## 界面

（有界面改动时：每个场景的改前改后对比图与录屏，上传了就贴外链，没上传就写本地位置；没有界面改动就删掉本节）

## 提交

- `<hash>` <代码提交标题>
- `<hash>` docs: add <改动简述> devlog
```

结尾带当前会话要求的 PR attribution。正文不要写裸 `@名字`。

### 8. 汇报

告诉用户 PR 链接、提交列表、验证结论与未执行项；有界面改动时直接附上改前改后对比图与录屏（按 references/ui-acceptance.md 的「交给人看」）。不合并、不删 worktree、不删分支。

## PR Review 速览

完整步骤见 [references/review-pr.md](references/review-pr.md)。最容易出错的几条先记住：

- 检出用 `review-checkout.ts <N>`：它核对拉到的 head 等于 `headRefOid`，detached 钉在 `../$NAME.worktrees/review/pr-<N>`。不在主 checkout 上 `gh pr checkout`，不放 `/tmp`。
- 外部 fork 的代码不可信，脚本不会给 fork PR 装依赖：先用 `exec-surface.ts <N>` 收集它对依赖清单、锁文件、包管理器配置、`scripts/`、git hooks、`.github/`、测试配置、agent 配置与指令的改动，读完确认无害后才运行 `install-deps.ts` 和测试。
- PR 上的 CI 往往不跑全量测试：先读 `.github/workflows/` 弄清实际跑了什么，没覆盖的合并前在本地跑。
- 发评论、approve、推送到 fork、合并都是对外动作，用户明确授权后才做；合并用 `merge-pr.ts <N> --execute`，它只合并 review 过的那个提交。
- 界面改动：用项目的截图脚本成对拍合并基点与 PR head，交互改动派 QA subagent 录屏，结论里直接放图（见 [references/ui-acceptance.md](references/ui-acceptance.md)）。

## 反例（常犯）

- 绕过脚本手敲 git 命令建 worktree，或在脚本报冲突后删目录、`--force`、换个名字硬建：脚本拦下的情况正是要交给用户决定的。
- 在主 checkout 上切分支、stash、直接改代码：违背「一个 feature 一个 worktree」的约定，也会打断主目录上其它进行中的事。
- 实现需求后只汇报改动就收工，留下未提交的 worktree：用户要的是一个能审的 PR。
- 先写 devlog 再 rebase：devlog 里的提交 hash 随即失效。
- 界面改动只交一段外观描述：人得逐字想象，描述还未必和实际一致；给改前改后对比图或录屏。

## 例外情况

纯粹增加和修改 `doc/design/` PRD 的需求，可以直接在 `$BASE` 上做，不开 worktree、不开 PR；但不包括只接收发布合并的分支。AGENTS.md 另有规定的从其规定。
