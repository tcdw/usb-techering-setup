import { join } from "node:path";
import { parseArgs } from "node:util";
import { StopError, UsageError, log, parsePrNumber, runMain } from "./lib/cli.ts";
import { prSummary, viewPr } from "./lib/gh.ts";
import { git, gitOk, gitOut, shortSha } from "./lib/git.ts";
import { planInstall, runInstall } from "./lib/install.ts";
import type { InstallResult } from "./lib/install.ts";
import { baseRefspec, fetchFromOrigin, resolveBase } from "./lib/remote.ts";
import { describeWorktree, pathState, repoContext, statusLines } from "./lib/repo.ts";

const USAGE = `用法：node review-checkout.ts <PR 号> [选项]

把 PR 的 head 检出到 ../<仓库文件夹名>.worktrees/review/pr-<N>（detached，钉在 headRefOid）。
已有这个 review worktree 且干净时切到新的 head。本仓库分支的 PR 顺带装依赖；
外部 fork 的 PR 不装，审完执行面再运行 install-deps.ts。
结果是 stdout 上的一个 JSON；进度在 stderr。

选项：
  --base <分支>      集成分支（AGENTS.md 指定时传入）；默认远端有 develop 用 develop，否则用远端默认分支
  --install <命令>   安装依赖的命令（AGENTS.md 指定时传入）；默认按锁文件选
  --no-install       不安装依赖
  --repo <路径>      仓库里的任意目录，默认当前目录`;

function mergeWithBase(reviewPath: string, base: string) {
  const result = git(reviewPath, [
    "merge-tree",
    "--write-tree",
    "--name-only",
    "--no-messages",
    `refs/remotes/origin/${base}`,
    "HEAD",
  ]);
  if (result.code === 0) return { clean: true, conflicts: [] as string[] };
  if (result.code === 1) {
    const files = result.stdout.split("\n").filter((line) => line !== "").slice(1);
    return { clean: false, conflicts: [...new Set(files)] };
  }
  return { clean: null, conflicts: [] as string[], error: result.stderr.trim() };
}

runMain(USAGE, () => {
  const { values, positionals } = parseArgs({
    options: {
      base: { type: "string" },
      install: { type: "string" },
      "no-install": { type: "boolean" },
      repo: { type: "string" },
    },
    allowPositionals: true,
  });
  if (positionals.length !== 1) throw new UsageError("需要且只需要一个 PR 号。");
  if (values.install !== undefined && values["no-install"]) {
    throw new UsageError("--install 与 --no-install 不能同时使用。");
  }
  const number = parsePrNumber(positionals[0]!);
  const warnings: string[] = [];
  const repo = repoContext(values.repo ?? process.cwd());
  const main = repo.mainCheckout;

  const { base, source } = resolveBase(main, values.base);
  const pr = viewPr(main, number);
  if (pr.baseRefName !== base) {
    throw new StopError(
      "base-mismatch",
      `PR #${number} 的目标分支是 ${pr.baseRefName}，不是集成分支 ${base}。把这点报告给用户，不要按 ${base} 的标准继续 review。`,
      { pr: prSummary(pr), base, prBase: pr.baseRefName },
    );
  }
  if (pr.state !== "OPEN") warnings.push(`PR 状态是 ${pr.state}，不是 OPEN。`);

  const prRef = `refs/remotes/origin/pr/${number}`;
  fetchFromOrigin(main, [baseRefspec(base), `+refs/pull/${number}/head:${prRef}`], `origin ${base} 与 PR #${number}`);
  const oid = pr.headRefOid;
  const fetched = gitOut(main, ["rev-parse", prRef]);
  if (fetched !== oid) {
    throw new StopError(
      "head-moved",
      `拉到的 PR head 是 ${shortSha(fetched)}，gh 报告的是 ${shortSha(oid)}：期间可能又有推送，重新运行本脚本。`,
      { pr: prSummary(pr), fetched, headRefOid: oid },
    );
  }

  const reviewPath = join(repo.worktreesRoot, "review", `pr-${number}`);
  const state = pathState(reviewPath, repo.worktrees);
  let status: "created" | "updated" | "unchanged";
  let previousHead: string | null = null;
  if (state.kind === "worktree") {
    const existing = state.worktree;
    if (existing.prunable) {
      throw new StopError(
        "review-worktree-missing",
        `${reviewPath} 登记为 worktree，但目录已不存在。经用户同意运行 git worktree prune 后再重试。`,
        { reviewPath },
      );
    }
    if (!existing.detached) {
      throw new StopError(
        "review-path-not-detached",
        `${reviewPath} 是一个${describeWorktree(existing)}的 worktree，不是 detached 的 review worktree。报告给用户，不要改动它。`,
        { reviewPath },
      );
    }
    const dirty = statusLines(reviewPath);
    if (dirty.length > 0) {
      throw new StopError(
        "review-worktree-dirty",
        `${reviewPath} 有未提交的改动。报告给用户；不要 reset --hard，也不要 --force。`,
        { reviewPath, status: dirty.slice(0, 20) },
      );
    }
    previousHead = existing.head;
    if (previousHead === oid) {
      status = "unchanged";
    } else {
      log(`切换 review worktree 到 ${shortSha(oid)}`);
      gitOut(reviewPath, ["checkout", "--detach", oid]);
      status = "updated";
    }
  } else if (state.kind === "occupied") {
    throw new StopError(
      "path-occupied",
      `${reviewPath} 已存在且不是 worktree。报告给用户；不要删除目录，也不要 --force。`,
      { reviewPath },
    );
  } else {
    log(`创建 review worktree：${reviewPath}`);
    gitOut(main, ["worktree", "add", "--detach", reviewPath, oid], "worktree-add-failed");
    status = "created";
  }

  let newCommitsRange: string | null = null;
  if (status === "updated" && previousHead) {
    if (gitOk(main, ["merge-base", "--is-ancestor", previousHead, oid])) {
      newCommitsRange = `${previousHead}..${oid}`;
    } else {
      warnings.push("PR 的历史被改写过（force-push），上次 review 的提交不是新 head 的祖先：需要整体重新 review。");
    }
  }

  const result = {
    status,
    pr: prSummary(pr),
    base,
    baseSource: source,
    headRefOid: oid,
    reviewPath,
    mainCheckout: main,
    worktreesRoot: repo.worktreesRoot,
    previousHead,
    newCommitsRange,
    diffRange: `origin/${base}...HEAD`,
    behindBase: Number(gitOut(reviewPath, ["rev-list", "--count", `HEAD..refs/remotes/origin/${base}`])),
    mergeWithBase: mergeWithBase(reviewPath, base),
  };

  let install: InstallResult | { ran: false; skipped: string };
  if (pr.isCrossRepository) {
    install = { ran: false, skipped: "fork-pr" };
    warnings.push("外部 fork 的 PR：没有安装依赖。先运行 exec-surface.ts 收集执行面的改动并读完，确认无害后再运行 install-deps.ts。");
  } else if (values["no-install"]) {
    install = { ran: false, skipped: "--no-install" };
  } else {
    try {
      install = runInstall(reviewPath, planInstall(reviewPath, values.install, warnings), warnings);
    } catch (error) {
      if (error instanceof StopError) Object.assign(error.details, result, { warnings });
      throw error;
    }
  }
  return { ...result, install, warnings };
});
