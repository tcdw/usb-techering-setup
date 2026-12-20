import { join } from "node:path";
import { parseArgs } from "node:util";
import { StopError, UsageError, log, parsePrNumber, runMain } from "./lib/cli.ts";
import { gitOut } from "./lib/git.ts";
import { describeWorktree, pathState, refExists, repoContext, statusLines } from "./lib/repo.ts";

const USAGE = `用法：node review-cleanup.ts <PR 号> [--repo <路径>]

PR 合并或关闭后，移除干净的 review worktree（../<仓库文件夹名>.worktrees/review/pr-<N>）
和 refs/remotes/origin/pr/<N>。工作区不干净时停下，不 --force。
feature worktree 与分支不在这里清理。结果是 stdout 上的一个 JSON。`;

runMain(USAGE, () => {
  const { values, positionals } = parseArgs({
    options: { repo: { type: "string" } },
    allowPositionals: true,
  });
  if (positionals.length !== 1) throw new UsageError("需要且只需要一个 PR 号。");
  const number = parsePrNumber(positionals[0]!);
  const repo = repoContext(values.repo ?? process.cwd());
  const main = repo.mainCheckout;
  const reviewPath = join(repo.worktreesRoot, "review", `pr-${number}`);
  const warnings: string[] = [];

  let worktree: "removed" | "absent";
  const state = pathState(reviewPath, repo.worktrees);
  if (state.kind === "worktree") {
    const existing = state.worktree;
    if (existing.prunable) {
      throw new StopError(
        "review-worktree-missing",
        `${reviewPath} 登记为 worktree，但目录已不存在。经用户同意运行 git worktree prune。`,
        { reviewPath },
      );
    }
    if (!existing.detached) {
      throw new StopError(
        "review-path-not-detached",
        `${reviewPath} 是一个${describeWorktree(existing)}的 worktree，不是 review worktree。不清理，报告给用户。`,
        { reviewPath },
      );
    }
    const dirty = statusLines(reviewPath);
    if (dirty.length > 0) {
      throw new StopError(
        "review-worktree-dirty",
        `${reviewPath} 有未提交的改动。报告给用户；不要 --force。`,
        { reviewPath, status: dirty.slice(0, 20) },
      );
    }
    log(`移除 review worktree：${reviewPath}`);
    gitOut(main, ["worktree", "remove", reviewPath], "worktree-remove-failed", "git worktree remove 失败。报告给用户；不要 --force。");
    worktree = "removed";
  } else if (state.kind === "occupied") {
    throw new StopError(
      "path-occupied",
      `${reviewPath} 存在但不是 worktree。不清理，报告给用户；不要删除目录。`,
      { reviewPath },
    );
  } else {
    if (state.kind === "empty-dir") warnings.push(`${reviewPath} 是一个空目录，没有动它。`);
    worktree = "absent";
  }

  const ref = `refs/remotes/origin/pr/${number}`;
  const refDeleted = refExists(main, ref);
  if (refDeleted) gitOut(main, ["update-ref", "-d", ref]);
  return { reviewPath, worktree, ref, refDeleted, warnings };
});
