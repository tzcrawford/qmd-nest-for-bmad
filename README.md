# qmd-nest-for-bmad

Start a project with its plans in one git repo and its code in another, nested inside it. One command sets up:

- **Planning with the [BMad Method](https://github.com/bmad-code-org/BMAD-METHOD) v7:** its skills, plus settings that point them at your code.
- **A git worktree for each feature:** the code repo is a bare clone, so several features can be open side by side.
- **Search over your docs with [QMD](https://github.com/tobi/qmd):** a local index of your decisions, plans and logs, updated on every commit and pull.
- **Agent instructions:** an `AGENTS.md` that says where knowledge goes and how to work across the two repos.

```text
my-app-planning/                 planning repo: start your coding agent here
├── AGENTS.md                    rules for agents (CLAUDE.md imports it)
├── _bmad-output/                indexed by QMD
│   ├── status.md                what's happening now
│   ├── decisions.md             what was decided, and why
│   └── ...                      plans, specs and tickets from BMad
├── memory/                      dated work logs, indexed by QMD
├── _bmad/custom/workspace.md    tells BMad which repo is which
├── scripts/update_qmd.sh        reindexes the docs; git hooks run it
├── .template-version            which templates the project has, for updates
├── .qmd/                        the search index, ignored by git
└── repos/                       ignored by the planning repo
    └── my-app.git/              bare clone of the code repo
        ├── main/                worktree
        └── new-login/           worktree for a feature
```

## Why use this

Coding agents write a lot besides code: plans, tickets, decisions and logs. Where those files live decides how much they help you later. Each part of this layout solves a problem:

- **Plans stay out of the code's history.** Planning files change all the time. In the code repo, they fill up its commits and pull requests, and everyone who clones the code gets them. Here they have a repo of their own, so they keep their full history, and you can share the code without sharing the plans.
- **Features sit side by side.** With a single checkout, switching features means putting half-done work aside, and two agents working at once overwrite each other's files. Here each feature has its own branch and its own folder.
- **One session reaches everything.** When plans and code are in unrelated folders, an agent started in one doesn't see the other. Here the code is nested inside the planning repo, so one session has the plans and every open feature. The settings also tell BMad's skills which repo is which, so that code changes go to the worktree you name.
- **Past decisions can be found.** An agent that doesn't know why something was decided may undo it, and reading every old file to find out is slow. Here you and your agents can search all of it by keyword or by meaning. The index stays on your machine.
- **A new session can pick up where the last one stopped.** Agents start each session without the last one's context. Here `status.md` says what's happening now, `decisions.md` says why, and the logs in `memory/` say what was done. `AGENTS.md` tells agents how to use them and to keep them up to date.

### What BMad already does

BMad recommends this kind of layout. For work across several repos, [its help](https://github.com/bmad-code-org/BMAD-METHOD/blob/v7.3.0/skills/method/bmod-method/help/monorepo-and-polyrepo.md) advises keeping planning output in its own git repo, and using bare repos with worktrees for the code. BMad's tools work in that layout, and its agents can create the planning repo when you set up ticket storage or move from v6. The rest is left to you. This project builds all of it with one command, for a single code repo, and adds search.

| | BMad Method | This project adds |
|---|---|---|
| Separate planning repo | Advice in its help. Its agents can create one for its output folder | One repo for the output, BMad's skills and settings, and the work logs, created from the start |
| Bare code repo with worktrees | Advice in its help. Its tools find their settings from inside a worktree, and can use temporary worktrees for large builds | The bare repo, a first worktree, and commands for the rest |
| Telling skills which repo is which | A settings file for rules like this | The rules, already written |
| Searching your own plans and decisions | A setting to register a search tool | QMD, set up, registered, and updated on every commit and pull |
| Status, decisions and work logs | Tickets, build results and run logs | `status.md`, `decisions.md`, `memory/`, and rules for using them |

This was checked against BMad Method v7.3.0. The advice is about the layout: BMad doesn't recommend or endorse this project.

### When you don't need it

BMad's normal setup, inside your code repo, is simpler. It's enough if you're happy to keep plans next to the code, and have few enough documents to look through by hand. You can still use git worktrees with it.

This project also nests only one code repo. If your product is made of several, follow BMad's advice above instead.

## Requirements

- Linux or macOS, with bash and [git](https://git-scm.com) 2.31 or newer. It's tested on Linux (x64) and on macOS 15 (Intel), with the bash 3.2 that macOS ships. Macs with an Apple chip should work too, but aren't tested yet.
- [Node.js](https://nodejs.org) 22 or newer
- [uv](https://docs.astral.sh/uv/getting-started/installation/)
- [QMD](https://github.com/tobi/qmd): `npm install -g @tobilu/qmd`. It needs version 2.6.3 or newer, and is tested with 2.9.0. Its first indexing downloads a model of about 300 MB.
- A coding agent, such as Claude Code, Codex, Cursor or OpenCode. BMad builds in a generated project were tested in Claude Code only, including builds with subagents and two at the same time. Builds in other agents are untested.

## Quick start

In the folder where you keep your projects:

```bash
git clone https://github.com/tzcrawford/qmd-nest-for-bmad.git
qmd-nest-for-bmad/new-project.sh my-app
```

This creates `my-app-planning/` with both repos and their first commits. The script pushes nothing. It ends by listing your next steps, such as adding remotes. Once the planning repo has a remote, your agents [push planning docs to it](#when-agents-push) without asking, so make it private if the docs shouldn't be public.

Then start your coding agent in `my-app-planning/` and say:

> hey bmad, where do I start?

### Options

| Option | What it does |
|---|---|
| `--dir DIR` | Creates the project in `DIR` instead of the current directory |
| `--code-remote URL` | Clones an existing code repo. An empty one works too. An `http` or `https` URL can't contain a username, password or token |
| `--planning-remote URL` | Sets the planning repo's `origin`. The same URL rule applies |
| `--agents LIST` | Coding agents that get the BMad skills, such as `claude-code,codex`. Default: `claude-code` |
| `--ask-before-push LIST` | Code branches that agents must [ask before pushing](#when-agents-push), such as `'main,release/*'`. Default: the code repo's default branch |
| `--bmad-ref REF` | BMad Method v7 release tag or branch. Default: `v7.3.0`, the version this was tested with. A release tag uses the installer of the same version if npm has one. Anything else uses the 7.3.0 installer |

For example, to plan for a code repo you already have:

```bash
new-project.sh my-app --code-remote git@github.com:you/my-app.git --agents codex
```

## Daily use

Run these from the planning repo.

**Start a feature.** Each one gets its own branch and folder:

```bash
git --git-dir=repos/my-app.git worktree add --no-track -b new-login repos/my-app.git/new-login main
```

**Open a branch that already exists on the remote**, such as a teammate's:

```bash
git --git-dir=repos/my-app.git fetch origin
git --git-dir=repos/my-app.git worktree add --track -b their-branch repos/my-app.git/their-branch origin/their-branch
```

If the branch name has a slash, such as `fix/login`, give the folder another name, such as `repos/my-app.git/fix-login`.

**Build it.** Name the worktree in your request, for example: "Build story 1.2 in the `new-login` worktree". BMad commits code there, and keeps tickets and results in the planning repo.

**Search past work.** Agents do this too, because `AGENTS.md` tells them to. This works anywhere inside the project, including the code worktrees:

```bash
qmd search "login session length"       # keywords, instant
qmd query "why did we drop passwords?"  # by meaning; first use downloads about 2 GB
```

**Search the code.** It's kept out of QMD and out of the planning repo on purpose, so search inside a worktree:

```bash
git -C repos/my-app.git/main grep "session"
```

**Clean up after a merge:**

```bash
git --git-dir=repos/my-app.git worktree remove repos/my-app.git/new-login
git --git-dir=repos/my-app.git branch -d new-login
```

The generated `README.md` covers setting up the same project on another machine, and moving it to another folder.

## When agents push

The generated `AGENTS.md` tells agents when they may push:

| What | Rule |
|---|---|
| Planning repo | Push right after each commit, without asking |
| Code branches on the ask-first list | Ask first |
| Other code branches | Push without asking |
| Force-pushes, tags, and deleting remote branches, in either repo | Always ask first |

Agents also ask before merging into the code repo's default branch, whatever the list says.

**Everyone who can read the planning repo's remote sees your plans, decisions and logs as soon as an agent commits them.** Nobody reviews them first. Use a private repo if they shouldn't be public.

**Choose the code branches.** The ask-first list holds the code repo's default branch, unless you set it when you create the project:

| `--ask-before-push` | Agents ask before pushing |
|---|---|
| not given | the default branch, such as `main` |
| `'main,release/*'` | `main` and every branch that starts with `release/` |
| `'*'` | every code branch |

Keep the quotes, so that your shell doesn't expand the `*`. Your list replaces the default, so include `main` if you want it.

**Change the rules later.** Edit "Pushing" in the project's `AGENTS.md`. The list is a line of its own there. To stop agents from pushing planning docs, change the "This repo" rule in that section.

**Enforce them.** These are instructions, and an agent can get them wrong. To block pushes to a code branch for certain, protect it on your host, for example with [GitHub's protected branches](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches). Your coding agent may also have its own permission settings, which can prompt you before any push.

## Customizing

Everything the script writes is in [`templates/`](templates). Edit those files to change what new projects start with. Existing projects get the changes when you [update them](#updating-a-project). In file names and contents, `@@NAME@@`, `@@PLANNING@@`, `@@MAIN@@`, `@@DATE@@`, `@@BMAD_VERSION@@`, `@@CODE_REMOTE@@`, `@@PLANNING_REMOTE@@` and `@@ASK_FIRST@@` are filled in. Files end in `.tmpl` so that git and coding agents don't treat them as this repo's own settings.

Some things you might change:

- **Pushing:** the "Pushing" section of `templates/AGENTS.md.tmpl`. See [When agents push](#when-agents-push).
- **What gets indexed:** `MASK` in `scripts/update_qmd.sh`.
- **BMad skills:** `_bmad/custom/`. Run `bmad-customize` in a project to change its settings with help.

## Updating a project

When this project's templates improve, you can bring the changes into projects you already have. Get the newest version of this tool, then name the planning repo to update:

```bash
git -C qmd-nest-for-bmad pull
qmd-nest-for-bmad/update-project.sh my-app-planning
```

- **Your edits are kept.** The script combines the template changes with yours, line by line. If you both changed the same line, it leaves both versions in the file, between `<<<<<<<` and `>>>>>>>`, and lists the file. Keep the one you want.
- **Your records aren't touched.** It never changes `memory/` or `_bmad-output/`.
- **You review the result.** It refuses to run while the planning repo has uncommitted changes, and leaves its own uncommitted. Commit them if you like them. To put them aside, run `git stash -u`.
- **Files you deleted, renamed or replaced stay that way.** The script lists the ones whose templates changed.

The script finds out what changed from the version in the project's `.template-version`. Releases before 0.2.0 didn't write that file, so name the release you created the project with:

```bash
qmd-nest-for-bmad/update-project.sh my-app-planning --from 0.1.1
```

Updates from those releases also bring the [push rules](#when-agents-push): agents start to push planning docs without asking.

If you changed `templates/` in your copy of this tool, commit that before you pull. Your changes reach your projects too. If you publish releases of your copy, raise the number in `templates/.template-version.tmpl` in the commit that you tag, and use the same number for the tag: `v0.2.0` for `0.2.0`.

## Updating BMad in a project

This is separate from the update above. Projects are held at the BMad release they were created with. To move one to a newer v7 release, run this in the planning repo with the new version and your agents:

```bash
npx bmad-method@7.3.0 install -m core-tools#v7.3.0,method#v7.3.0 -t claude-code -y
```

Then ask your agent to run `bmad setup`. If the installer said "installed, with problems", the new release has probably dropped some skills, and setup offers to remove the leftovers. Your settings in `_bmad/custom/` are kept.

## Good to know

- Git hooks reindex before a commit or pull command returns. This takes a few seconds, or longer after large changes.
- Each project has its own QMD index, so commits don't reindex your other projects, and searches don't find them. Start QMD's MCP server (`qmd mcp`) in the planning repo so that it serves this index.
- The code repo is bare, and Git 3.0 will refuse to use a bare repo unless `--git-dir` names it. That's why the commands here use `--git-dir`. Inside a worktree, git works as usual.
- New repos use SHA-1, as in Git 2. Git 3.0 plans to use SHA-256 by default, and a host that doesn't accept it would refuse your first push. If you make a remote yourself with Git 3.0, use `git init --bare --object-format=sha1`. An existing code repo keeps its format.
- If the code repo has a `.qmd/` index of its own, QMD uses that one inside the worktrees. Search from the planning repo's root instead.
- Only the code repo's default branch is cloned as a local branch. The others are available as `origin/<branch>`.
- Remote URLs are written to the generated `README.md`, which is why URLs with credentials are refused. Use SSH or a [git credential helper](https://git-scm.com/docs/gitcredentials).
- Worktree folders can't have slashes in their names, or match a folder git uses inside a bare repo, such as `hooks` or `logs`. New branches are named after their folder, so the same goes for them.
- The BMad installer runs with telemetry turned off.
- To delete a project, delete its folder. Its search index is inside.

## Testing

```bash
tests/run.sh
```

This creates real projects in a temporary folder and checks them, with its own git identity and QMD settings. It needs network access and takes a minute or two once QMD's model is downloaded. To try another BMad release, set `BMAD_REF`, for example `BMAD_REF=main tests/run.sh`. The update tests create projects with older releases, so they need this repo's git tags. On a small machine, `TEST_JOBS=2 tests/run.sh` runs fewer cases at once.

GitHub runs the same tests on Linux for every pull request and every push to `main`. Once a week it runs them on Linux and macOS, against BMad's `main` branch.

## License

[WTFPL](LICENSE). The BMad Method and QMD are separate projects with their own licenses, and are downloaded rather than included here.

This is an independent project. It isn't affiliated with or endorsed by BMad Code, LLC. BMad and BMad Method are trademarks of BMad Code, LLC.
