import { join } from "node:path";
import { parseArgs } from "node:util";
import { StopError, UsageError, log, parsePrNumber, runMain } from "./lib/cli.ts";
import { prChecks, viewPr } from "./lib/gh.ts";
import type { Check } from "./lib/gh.ts";
import { git, gitOut, run, shortSha } from "./lib/git.ts";
import { baseRefspec, fetchFromOrigin, resolveBase } from "./lib/remote.ts";
import { pathState, repoContext } from "./lib/repo.ts";

const USAGE = `用法：node merge-pr.ts <PR 号> [选项]

检查 PR 能不能合并：状态、目标分支、review 过的提交是否仍是 PR head、CI、request changes、
冲突、仓库的合并方式。默认只检查并给出合并命令；加 --execute 才真正合并，
且总是带 --match-head-commit <review 过的提交>。
结果是 stdout 上的一个 JSON；进度在 stderr。

选项：
  --execute            检查全部通过后执行 gh pr merge（只在用户明确说「合并」后使用）
  --method <方式>      merge | squash | rebase（AGENTS.md 规定时传入）；默认跟随仓库历史
  --head <提交>        review 过的提交；默认取 review worktree 当前的 HEAD
  --allow-no-checks    PR 上没有任何 CI check 也放行（确认 workflow 本来就不在 PR 上触发后才用）
  --base <分支>        集成分支（AGENTS.md 指定时传入）
  --repo <路径>        仓库里的任意目录，默认当前目录`;

const METHODS: readonly string[] = ["merge", "squash", "rebase"];

function label(check: Check): string {
  return check.workflow ? `${check.workflow} / ${check.name}` : check.name;
}

function detectMethod(main: string, base: string): { method: string | null; source: string } {
  const target = `refs/remotes/origin/${base}`;
  const merges = gitOut(main, ["log", "--merges", "--format=%s", "-20", target]);
  if (/^Merge pull request #\d+ from /m.test(merges)) return { method: "merge", source: "history" };
  const subjects = gitOut(main, ["log", "--first-parent", "--no-merges", "--format=%s", "-20", target]);
  if (/\(#\d+\)$/m.test(subjects)) return { method: null, source: "history-squash" };
  return { method: "merge", source: "default" };
}

runMain(USAGE, () => {
  const { values, positionals } = parseArgs({
    options: {
      execute: { type: "boolean" },
      method: { type: "string" },
      head: { type: "string" },
      "allow-no-checks": { type: "boolean" },
      base: { type: "string" },
      repo: { type: "string" },
    },
    allowPositionals: true,
  });
  if (positionals.length !== 1) throw new UsageError("需要且只需要一个 PR 号。");
  if (values.method !== undefined && !METHODS.includes(values.method)) {
    throw new UsageError(`--method 只能是 ${METHODS.join(" / ")}。`);
  }
  const number = parsePrNumber(positionals[0]!);
  const repo = repoContext(values.repo ?? process.cwd());
  const main = repo.mainCheckout;
  const { base } = resolveBase(main, values.base);
  fetchFromOrigin(main, [baseRefspec(base)], `origin ${base}`);
  const pr = viewPr(main, number);
  const problems: string[] = [];
  const warnings: string[] = [];

  if (pr.state !== "OPEN") problems.push(`PR 状态是 ${pr.state}，不是 OPEN。`);
  if (pr.isDraft) problems.push("PR 还是草稿（draft）。");
  if (pr.baseRefName !== base) problems.push(`PR 的目标分支是 ${pr.baseRefName}，不是集成分支 ${base}。`);

  // The commit that was reviewed is what gets merged; anything pushed afterwards needs review first.
  const reviewPath = join(repo.worktreesRoot, "review", `pr-${number}`);
  let reviewed: string | null = null;
  let reviewedFrom: string | null = null;
  if (values.head !== undefined) {
    const result = git(main, ["rev-parse", "--verify", "--quiet", `${values.head}^{commit}`]);
    if (result.code === 0) {
      reviewed = result.stdout.trim();
      reviewedFrom = "--head";
    } else {
      problems.push(`--head ${values.head} 在本地找不到对应的提交。`);
    }
  } else {
    const state = pathState(reviewPath, repo.worktrees);
    if (state.kind === "worktree" && !state.worktree.prunable && state.worktree.head) {
      reviewed = state.worktree.head;
      reviewedFrom = reviewPath;
    } else {
      problems.push(`没有找到 review worktree ${reviewPath}：先用 review-checkout.ts 检出并 review；在别处 review 过就用 --head <提交> 指明。`);
    }
  }
  if (reviewed && reviewed !== pr.headRefOid) {
    problems.push(`PR head 已是 ${shortSha(pr.headRefOid)}，review 过的是 ${shortSha(reviewed)}：重新运行 review-checkout.ts，review 新增的提交。`);
  }

  if (pr.reviewDecision === "CHANGES_REQUESTED") problems.push("PR 上有未处理的 request changes。");
  if (pr.mergeable === "CONFLICTING") problems.push("PR 与目标分支有冲突。");
  if (pr.mergeable === "UNKNOWN") warnings.push("GitHub 还没算出 PR 是否可合并（mergeable: UNKNOWN）。");

  log("读取 CI 状态…");
  let checks: Record<string, unknown> | null = null;
  const checkResult = prChecks(main, number);
  if ("error" in checkResult) {
    problems.push(`读取 CI 状态失败：${checkResult.error}`);
  } else {
    const list = checkResult.checks;
    const failing = list.filter((check) => check.bucket === "fail" || check.bucket === "cancel");
    const pending = list.filter((check) => check.bucket === "pending");
    if (failing.length > 0) problems.push(`CI 没通过：${failing.map(label).join("、")}`);
    if (pending.length > 0) problems.push(`CI 还在运行：${pending.map(label).join("、")}`);
    if (list.length === 0) {
      const workflows = git(main, ["ls-tree", "--name-only", `refs/remotes/origin/${base}`, ".github/workflows/"]).stdout.trim();
      if (workflows !== "" && !values["allow-no-checks"]) {
        problems.push("PR 上没有任何 CI check，但 .github/workflows/ 里有 workflow：可能还在排队，或 fork 的 workflow 等维护者批准。确认这些 workflow 本来就不在 PR 上触发后，再加 --allow-no-checks。");
      } else {
        warnings.push("PR 上没有任何 CI check。");
      }
    }
    checks = {
      total: list.length,
      passed: list.filter((check) => check.bucket === "pass").length,
      skipped: list.filter((check) => check.bucket === "skipping").length,
      failing: failing.map(label),
      pending: pending.map(label),
    };
  }

  const detected = values.method !== undefined ? { method: values.method, source: "--method" } : detectMethod(main, base);
  if (!detected.method) {
    problems.push("最近的提交标题以 (#N) 结尾，像是 squash 合并，和默认的 merge commit 不一致：按 AGENTS.md 或用户的决定加 --method。");
  }

  if (problems.length > 0) {
    throw new StopError("not-ready", `PR #${number} 现在不能合并。`, { problems, warnings, checks, headRefOid: pr.headRefOid });
  }

  const args = ["pr", "merge", String(number), `--${detected.method}`, "--match-head-commit", reviewed!];
  const summary = {
    pr: { number: pr.number, title: pr.title, url: pr.url },
    base,
    method: detected.method,
    methodSource: detected.source,
    headRefOid: reviewed,
    reviewedFrom,
    checks,
    command: `gh ${args.join(" ")}`,
  };
  if (!values.execute) return { ready: true, merged: false, ...summary, warnings };

  log(`合并：gh ${args.join(" ")}`);
  const result = run("gh", args, main);
  if (result.code !== 0) {
    throw new StopError(
      "merge-failed",
      "gh pr merge 失败。不要去掉 --match-head-commit 重试；PR 有新推送就回到 review。",
      { ...summary, stderr: result.stderr.trim(), warnings },
    );
  }
  return { ready: true, merged: true, ...summary, warnings };
});
