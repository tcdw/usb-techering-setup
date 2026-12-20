import { StopError } from "./cli.ts";
import { run } from "./git.ts";

export interface PullRequest {
  number: number;
  title: string;
  url: string;
  state: string;
  isDraft: boolean;
  author: { login: string } | null;
  baseRefName: string;
  headRefName: string;
  headRefOid: string;
  headRepository: { name: string } | null;
  headRepositoryOwner: { login: string } | null;
  isCrossRepository: boolean;
  maintainerCanModify: boolean;
  mergeable: string;
  mergeStateStatus: string;
  reviewDecision: string;
}

const PR_FIELDS = [
  "number",
  "title",
  "url",
  "state",
  "isDraft",
  "author",
  "baseRefName",
  "headRefName",
  "headRefOid",
  "headRepository",
  "headRepositoryOwner",
  "isCrossRepository",
  "maintainerCanModify",
  "mergeable",
  "mergeStateStatus",
  "reviewDecision",
].join(",");

export function viewPr(cwd: string, number: number): PullRequest {
  const result = run("gh", ["pr", "view", String(number), "--json", PR_FIELDS], cwd);
  if (result.code !== 0) {
    throw new StopError(
      "gh-failed",
      `gh pr view ${number} 失败（PR 不存在、gh 未登录，或仓库有多个 remote 却没设 gh repo set-default）。`,
      { stderr: result.stderr.trim() },
    );
  }
  const pr = JSON.parse(result.stdout) as PullRequest;
  if (typeof pr.headRefOid !== "string" || pr.headRefOid === "") {
    throw new StopError("gh-failed", `gh pr view ${number} 没有返回 headRefOid。`);
  }
  return pr;
}

export interface Check {
  name: string;
  state: string;
  /** pass | fail | pending | skipping | cancel */
  bucket: string;
  workflow: string;
}

export type ChecksResult = { checks: Check[] } | { error: string };

export function prChecks(cwd: string, number: number): ChecksResult {
  const result = run("gh", ["pr", "checks", String(number), "--json", "name,state,bucket,workflow"], cwd);
  // gh exits non-zero for failing (1) or pending (8) checks but still prints the JSON.
  const text = result.stdout.trim();
  if (text.startsWith("[")) return { checks: JSON.parse(text) as Check[] };
  if (/no checks reported/i.test(result.stderr)) return { checks: [] };
  return { error: result.stderr.trim() || `gh pr checks 退出码 ${result.code}` };
}

export function prSummary(pr: PullRequest): Record<string, unknown> {
  const owner = pr.headRepositoryOwner?.login;
  const repo = pr.headRepository?.name;
  return {
    number: pr.number,
    title: pr.title,
    url: pr.url,
    state: pr.state,
    author: pr.author?.login ?? null,
    headRefName: pr.headRefName,
    headRepository: owner && repo ? `${owner}/${repo}` : null,
    isCrossRepository: pr.isCrossRepository,
    maintainerCanModify: pr.maintainerCanModify,
  };
}
