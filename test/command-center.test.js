// Tests for the parts of command-center.js that do not need Rex or GitHub.
// Run them with: node --test test/

"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const cc = require("../command-center.js");

test("parseToml reads strings, numbers, bools and arrays on many lines", () => {
  const cfg = cc.parseToml(`
# a comment
query = "is:pr is:open # not a comment"
refresh_seconds = 60   # a comment after a value
show_drafts = false
exclude_repos = [
  "acme/website",  # one
  'acme/docs',
]
[section]
follow = true
`);
  assert.equal(cfg.query, "is:pr is:open # not a comment");
  assert.equal(cfg.refresh_seconds, 60);
  assert.equal(cfg.show_drafts, false);
  assert.deepEqual(cfg.exclude_repos, ["acme/website", "acme/docs"]);
  assert.equal(cfg.follow, true);
});

test("makeConfig gives defaults and a minimum refresh time", () => {
  const cfg = cc.makeConfig({ refresh_seconds: 5, query: "  ", exclude_repos: "x" });
  assert.equal(cfg.refresh_seconds, 30);
  assert.equal(cfg.query, "is:pr is:open author:@me archived:false");
  assert.deepEqual(cfg.exclude_repos, []);
  assert.equal(cfg.follow, true);
  assert.equal(cc.makeConfig({ follow: false }).follow, false);
});

test("searchQuery adds excluded repos, drafts and the sort", () => {
  const q = cc.searchQuery(
    cc.makeConfig({ exclude_repos: ["acme/web", "bad name", "x/y repo:evil/z"], show_drafts: false }),
  );
  assert.equal(q, "is:pr is:open author:@me archived:false -repo:acme/web draft:false sort:updated-desc");
  assert.equal(cc.searchQuery(cc.makeConfig({ query: "is:pr sort:created-asc" })), "is:pr sort:created-asc");
});

test("makeConfig keeps merged_hours = 0, and replaces a bad value", () => {
  assert.equal(cc.makeConfig({}).merged_hours, 3);
  assert.equal(cc.makeConfig({ merged_hours: 0 }).merged_hours, 0);
  assert.equal(cc.makeConfig({ merged_hours: 12 }).merged_hours, 12);
  assert.equal(cc.makeConfig({ merged_hours: -1 }).merged_hours, 3);
  assert.equal(cc.makeConfig({ merged_hours: "many" }).merged_hours, 3);
});

test("mergedQuery replaces open with merged in the last merged_hours", () => {
  const now = Date.parse("2026-12-10T12:00:00.000Z");
  const cfg = cc.makeConfig({ exclude_repos: ["acme/web"], show_drafts: false });
  assert.equal(
    cc.mergedQuery(cfg, now),
    "is:pr author:@me archived:false is:merged merged:>=2026-12-10T09:00:00Z -repo:acme/web draft:false sort:updated-desc",
  );
  assert.equal(
    cc.mergedQuery(cc.makeConfig({ query: "state:open is:pr reopened:x", merged_hours: 1 }), now),
    "is:pr reopened:x is:merged merged:>=2026-12-10T11:00:00Z sort:updated-desc",
  );
  assert.equal(cc.mergedQuery(cc.makeConfig({ merged_hours: 0 }), now), "");
});

test("combinePrs shows each PR one time, newest first", () => {
  const node = (number, updatedAt, state = "OPEN") => ({
    number,
    url: `https://github.com/acme/web/pull/${number}`,
    title: `PR ${number}`,
    state,
    updatedAt,
    repository: { nameWithOwner: "acme/web" },
  });
  const data = {
    open: { nodes: [node(3, "2026-12-10T10:00:00Z"), node(1, "2026-12-01T10:00:00Z"), null] },
    merged: { nodes: [node(2, "2026-12-10T11:00:00Z", "MERGED"), node(3, "2026-12-10T10:00:00Z")] },
  };
  const numbers = (prs) => prs.map((p) => p.number);
  assert.deepEqual(numbers(cc.combinePrs(data, cc.makeConfig({}))), [2, 3, 1]);
  // A query with its own sort keeps the order: the open PRs, then the merged PRs.
  assert.deepEqual(numbers(cc.combinePrs(data, cc.makeConfig({ query: "is:pr sort:created-asc" }))), [3, 1, 2]);
  assert.deepEqual(numbers(cc.combinePrs({ open: { nodes: [node(5, "2026-12-01T00:00:00Z")] } }, cc.makeConfig({}))), [5]);
  assert.deepEqual(cc.combinePrs(undefined, cc.makeConfig({})), []);
});

test("ciState: one failure fails, a running check is pending", () => {
  assert.equal(cc.ciState([]), "");
  assert.equal(cc.ciState(null), "");
  assert.equal(cc.ciState([{ status: "COMPLETED", conclusion: "SUCCESS" }, { state: "SUCCESS" }]), "pass");
  assert.equal(cc.ciState([{ status: "IN_PROGRESS" }, { status: "COMPLETED", conclusion: "SUCCESS" }]), "pending");
  assert.equal(cc.ciState([{ status: "IN_PROGRESS" }, { status: "COMPLETED", conclusion: "FAILURE" }]), "fail");
  assert.equal(cc.ciState([{ state: "PENDING" }]), "pending");
  assert.equal(cc.ciState([{ state: "ERROR" }]), "fail");
});

test("prMarks: conflicts win over CI, and merged shows only its mark", () => {
  const base = { state: "OPEN", review: "APPROVED", ci: "pass", mergeable: "MERGEABLE", comments: 2 };
  assert.deepEqual(cc.prMarks(base), { review: "📝", ci: "✅", comments: "💬" });
  assert.deepEqual(cc.prMarks({ ...base, mergeable: "CONFLICTING" }).ci, "🔀");
  assert.deepEqual(cc.prMarks({ ...base, state: "MERGED" }), { review: "", ci: "🟣", comments: "" });
  assert.deepEqual(cc.prMarks({ ...base, review: "CHANGES_REQUESTED", ci: "", comments: 0 }), {
    review: "",
    ci: "",
    comments: "",
  });
});

test("toPr reads a search node, and removes control characters from text", () => {
  const pr = cc.toPr({
    number: 7,
    title: "fix:\x1b]0;evil\x07 the\nthing",
    url: "https://github.com/acme/web/pull/7",
    state: "OPEN",
    isDraft: true,
    mergeable: "MERGEABLE",
    reviewDecision: "APPROVED",
    updatedAt: "2026-12-01T10:00:00Z",
    repository: { nameWithOwner: "acme/web" },
    headRefName: "fix/thing",
    headRepository: { nameWithOwner: "me/web" },
    commits: { nodes: [{ commit: { statusCheckRollup: { contexts: { nodes: [{ state: "SUCCESS" }] } } } }] },
    reviewThreads: { nodes: [{ isResolved: false }, { isResolved: true }] },
  });
  assert.equal(pr.title, "fix: ]0;evil the thing");
  assert.equal(pr.repo, "acme/web");
  assert.equal(pr.branch, "fix/thing");
  assert.equal(pr.headRepo, "me/web");
  assert.equal(pr.draft, true);
  assert.equal(pr.ci, "pass");
  assert.equal(pr.comments, 1);
  assert.equal(pr.updatedAt, Date.parse("2026-12-01T10:00:00Z"));
});

test("remoteRepo reads each URL form of a GitHub remote", () => {
  assert.equal(cc.remoteRepo("git@github.com:Acme/Web.git"), "acme/web");
  assert.equal(cc.remoteRepo("https://github.com/acme/web"), "acme/web");
  assert.equal(cc.remoteRepo("https://github.com/acme/web.git/"), "acme/web");
  assert.equal(cc.remoteRepo("ssh://git@github.com/acme/my.repo.git"), "acme/my.repo");
  assert.equal(cc.remoteRepo("nothing"), "");
});

test("worksOn needs the branch and a remote of the repo or of the fork", () => {
  const pr = { branch: "fix/x", repo: "Acme/Web", headRepo: "me/web" };
  assert.equal(cc.worksOn({ branches: ["fix/x"], repos: ["acme/web"] }, pr), true);
  assert.equal(cc.worksOn({ branches: ["wt/x", "fix/x"], repos: ["me/web"] }, pr), true);
  assert.equal(cc.worksOn({ branches: ["fix/x"], repos: ["other/web"] }, pr), false);
  assert.equal(cc.worksOn({ branches: ["main"], repos: ["acme/web"] }, pr), false);
  assert.equal(cc.worksOn({ branches: ["fix/x"], repos: ["acme/web"] }, null), false);
});

// A tab with a pane on the left and two panes on the right, one over the
// other, as session.view gives it.
const WINDOW = {
  window_id: "window:1",
  layers: [
    {
      kind: "tiled",
      blocks: [{ block_id: "a" }, { block_id: "b" }, { block_id: "c" }],
      layout: {
        rect: [0, 0, 1, 1],
        split: {
          before: { rect: [0, 0, 0.5, 1], block_id: "a" },
          after: {
            rect: [0.5, 0, 0.5, 1],
            split: {
              before: { rect: [0.5, 0, 0.5, 0.5], block_id: "b" },
              after: { rect: [0.5, 0.5, 0.5, 0.5], block_id: "c" },
            },
          },
        },
      },
    },
    { kind: "floating", blocks: [{ block_id: "f" }] },
  ],
};

test("rightEdge finds the top pane at the right edge, and can skip one", () => {
  assert.equal(cc.rightEdge(WINDOW), "b");
  assert.equal(cc.rightEdge(WINDOW, "b"), "c");
  assert.equal(cc.rightEdge({ layers: [{ kind: "tiled", layout: { rect: [0, 0, 1, 1], block_id: "z" } }] }), "z");
  assert.equal(cc.rightEdge(undefined), "");
});

test("blocksOf lists the blocks of all layers", () => {
  assert.deepEqual(cc.blocksOf(WINDOW), ["a", "b", "c", "f"]);
  assert.deepEqual(cc.blocksOf(null), []);
});

test("leavesOf lists the tiled panes with their rectangles", () => {
  assert.deepEqual(cc.leavesOf(WINDOW), [
    { id: "a", rect: [0, 0, 0.5, 1] },
    { id: "b", rect: [0.5, 0, 0.5, 0.5] },
    { id: "c", rect: [0.5, 0.5, 0.5, 0.5] },
  ]);
  assert.deepEqual(cc.leavesOf(undefined), []);
});

test("splitRatio gives the list the same share of each tab, within limits", () => {
  assert.equal(cc.splitRatio(0, 1), 0.62);
  assert.equal(cc.splitRatio(0.3, 0), 0.62);
  // Beside a pane as wide as the tab, the list gets its share of the tab.
  assert.equal(cc.splitRatio(0.25, 1), 0.75);
  // Beside a pane with half of the tab, it gets the same share of the tab.
  assert.equal(cc.splitRatio(0.25, 0.5), 0.5);
  assert.equal(cc.splitRatio(0.05, 1), 0.9);
  assert.equal(cc.splitRatio(0.6, 0.5), 0.25);
});

test("panesOf lists terminal panes with their tab, and marks remote panes", () => {
  const panes = cc.panesOf({
    host_id: "h1",
    sessions: [
      {
        session_id: "s1",
        windows: [
          {
            window_id: "w1",
            focused_block_id: "b2",
            blocks: [
              { block_id: "b1", terminal: true, host_id: "h1", cwd: "/x" },
              { block_id: "b2", terminal: true, host_id: "h2", cwd: "/y" },
              { block_id: "b3", terminal: false },
            ],
          },
        ],
      },
    ],
  });
  assert.equal(panes.length, 2);
  assert.deepEqual(
    panes.map((p) => [p.block_id, p.session_id, p.window_id, p.focused, p.remote]),
    [
      ["b1", "s1", "w1", false, false],
      ["b2", "s1", "w1", true, true],
    ],
  );
});

test("width and fit count emoji as two cells", () => {
  assert.equal(cc.width("✅ ok"), 5);
  assert.equal(cc.width("é"), 1);
  assert.equal(cc.fit("hello world", 8), "hello w…");
  assert.equal(cc.fit("hello world", 7), "hello…");
  assert.equal(cc.fit("✅✅✅", 5), "✅✅…");
  assert.equal(cc.fit("short", 10), "short");
  assert.equal(cc.fit("x", 0), "");
});

test("keys reads arrows, mouse reports, Escape and plain keys", () => {
  const got = [...cc.keys("\x1b[Aj\x1b[<0;12;5M\x1b[<64;1;1M\x1b[99~\x1bq")];
  assert.deepEqual(got, [
    "up",
    "j",
    { button: 0, row: 5, press: true },
    { button: 64, row: 1, press: true },
    "",
    "esc",
    "q",
  ]);
});

test("groupByRepo keeps the order of the search", () => {
  const groups = cc.groupByRepo([
    { repo: "a/x", number: 1 },
    { repo: "b/y", number: 2 },
    { repo: "a/x", number: 3 },
  ]);
  assert.deepEqual(
    groups.map((g) => [g.repo, g.prs.map((p) => p.number)]),
    [
      ["a/x", [1, 3]],
      ["b/y", [2]],
    ],
  );
});
