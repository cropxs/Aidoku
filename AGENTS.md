# AGENTS.md — Codex / Cursor / 所有读 AGENTS.md 的 AI 工具必读

同步上游前，必须先完整读完 `UPSTREAM-SYNC.md`，并严格按里面的步骤做。不要只依赖 GitHub 网页 Sync fork，不要猜测上游地址，不要在 `main` 上改二改代码。提交时作者邮箱只能用匿名地址，见 `UPSTREAM-SYNC.md` 的隐私红线一节。

# 同步上游更新 / Syncing upstream — AI 工具必读（先读这份文件，再动手）

> **本文件是同步上游的唯一标准流程。README.md、AGENTS.md、CLAUDE.md、GEMINI.md、UPSTREAM-SYNC.md 里是同一份流程，内容冲突时以 UPSTREAM-SYNC.md 为准。**
> **适用工具：Codex、Claude Code、Antigravity / Gemini、Cursor、Copilot 等所有 AI 编程工具。开始任何上游同步工作前，必须先完整读完本文件。**

## 仓库状态（2026-11-30 已核实）

- 本仓库是 `cropxs/Aidoku`，**公开（Public）fork**。
- 上游（唯一可信的上游）：`https://github.com/Aidoku/Aidoku`（`upstream` remote，分支 `main`）。
- 本仓库地址（origin）：`https://github.com/cropxs/Aidoku`。
- 父级（parent）和根上游（source）都是 `Aidoku/Aidoku`。GitHub 网页上的 Sync fork 按钮直接同步根上游 Aidoku；本地 git 同步也用下面这套流程，`upstream` 只能是 `https://github.com/Aidoku/Aidoku`，不要用任何其他地址。
- `main` 分支是干净的上游快照（3806e4b），**上面没有任何二改提交**，只用来接上游；它落后根上游 main 13 提交。
- **真正的二改在 `feature/reader-memory-skip-toolbar` 分支**（19 条提交，内容与原提交逐条一致，作者已改为匿名地址，顶端 d9ac136），不要在 `main` 上直接改二改代码。
- 旧分支 `backup/2026-11-22-before-rework` 是二改的旧备份，已被取代，不要再用它。
- 二改核心（同步时绝对不能丢）：阅读器工具栏改动（`Aidoku/Features/Reader/Toolbar/ReaderToolbarView.swift`、`ReaderSliderView.swift`）、Webtoon 内存增长修复与跳章（`ReaderWebtoonViewController.swift`、`ReaderTemporaryPageStore.swift`、`ReaderPagedViewModel.swift` / `ReaderPagedViewController.swift`）、章节列表放底部工具栏、章节切换、漫画详情刷新按钮、书库刷新保留封面等，共 16 个文件（见 `git diff main...feature/reader-memory-skip-toolbar --stat`）。

## 提交时禁止泄露邮箱 / 隐私红线（每次提交前必读）

- 每次提交（commit）都会自带作者姓名和邮箱，提交时填什么邮箱，公开历史里就永远能看到什么邮箱。**这就是邮箱泄露的原因：之前用接口提交时，作者邮箱默认填的是账号绑定的真实邮箱。**
- **禁止用真实邮箱提交。** 所有提交的作者（author）和提交者（committer）必须且只能用 GitHub 匿名地址：`245668095+cropxs@users.noreply.github.com`，姓名用 `cropxs`。
- 提交前必须确认：GitHub 设置 → Emails → “Keep my email addresses private” 已打开，且 “Block command line pushes that expose my email” 已打开。没开就先停下来，让用户开，不要先提交。
- 提交后必须验证：用 `git log --format='%an %ae'` 或 GitHub API 查新提交，作者邮箱必须是上面那个匿名地址；一旦发现是真实邮箱，立即停下，不要再推新提交，并把那条提交重写掉再推。
- 禁止在仓库任何文件、提交说明、分支名里写真实邮箱、真实姓名、手机号，以及其他账号名。不要把本仓库与任何其他账号的仓库写在一起（不要写“从某某账号复刻/同步而来”之类会把两个账号关联起来的话）。

## 同步上游的标准步骤（按顺序，一步一步做）

```bash
# 0. 确认 remote（只做一次；如果 upstream 已存在就跳过）
git remote -v
git remote add upstream https://github.com/Aidoku/Aidoku.git

# 1. 拉取上游最新状态，先看，不急着合
git fetch upstream
git log --oneline upstream/main -10
git status   # 必须干净，有未提交改动先提交或 stash，禁止带着脏工作区同步

# 2. 先同步 main（main 没有二改，可以 fast-forward）
git checkout main
git merge --ff-only upstream/main
git push origin main

# 3. 再把二改分支 rebase 到新 main 上（不要 merge 上游进二改分支）
git checkout feature/reader-memory-skip-toolbar
git rebase main

# 4. 解决冲突（最容易冲突的文件，先重点看这几个）
#    Aidoku/Features/Reader/Toolbar/ReaderToolbarView.swift
#    Aidoku/Features/Reader/Toolbar/ReaderSliderView.swift
#    Aidoku/Features/Reader/Readers/Webtoon/ReaderWebtoonViewController.swift
#    Aidoku/Features/Reader/Readers/Paged/ReaderPagedViewController.swift
#    Aidoku/Features/Reader/Readers/Paged/ReaderPagedViewModel.swift
#    Aidoku/Features/Reader/ReaderViewController.swift
#    Aidoku/Features/Reader/ReaderTemporaryPageStore.swift
#    Aidoku/Features/Reader/ReaderChapterListView.swift
#    Aidoku/App/Navigation/NavigationController.swift
#    .github/workflows/nightly.yml
#    冲突解决原则：上游的通用改动要进来，二改的阅读器逻辑一个文件、一个函数都不能丢；
#    拿不准就停下来问用户，不要猜、不要删二改代码。
#    每解决一个文件就 git add <文件>，全部解决后 git rebase --continue

# 5. 验证（rebase 完成后必须做）
git log --oneline -8        # 确认顶端仍是二改相关提交，历史是线性的，没有 merge commit
git status                  # 必须干净
#    尽量跑一次构建检查（Xcode 构建 Aidoku，见上游 README / CI）

# 6. 推回仓库（rebase 改写了历史，必须用 --force-with-lease，禁止用 --force）
git push --force-with-lease origin feature/reader-memory-skip-toolbar
```

## 禁止事项

- 禁止用 `git push --force`、禁止删除 `feature/reader-memory-skip-toolbar` 或 `main` 分支。
- 禁止把二改代码推到上游 Aidoku/Aidoku 或任何其他公开仓库（除非用户明确要求提 PR）。
- 同步时不要动上游的 tag；本仓库没有自定义 tag，不要凭空创建。
- 如果 rebase 冲突涉及二改核心逻辑且无法确定上游意图，**停下来，汇报冲突文件和双方改动，等用户决定**，不要自行取舍后强推。
