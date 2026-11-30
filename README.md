<!-- BEGIN CROPS-UPSTREAM-SYNC (do not delete when syncing upstream) -->
## 同步上游更新 / Syncing upstream — 所有 AI 工具必读（Codex / Claude / Antigravity 等，先读这节，再动手）

> 同一份流程也写在 `UPSTREAM-SYNC.md`（标准版）、`AGENTS.md`（Codex / Cursor）、`CLAUDE.md`（Claude Code）、`GEMINI.md`（Antigravity / Gemini）里，各工具会自动读自己那份；内容冲突时以 `UPSTREAM-SYNC.md` 为准。
>
> - 本仓库是 `cropxs/Aidoku`，公开 fork；唯一上游是 `https://github.com/Aidoku/Aidoku`（`upstream` remote，分支 `main`）。
> - 父级和根上游都是 `Aidoku/Aidoku`，网页 Sync fork 直接同步根上游；本地同步按 `UPSTREAM-SYNC.md` 走。
> - **提交隐私红线：每次提交的作者邮箱只能用 `245668095+cropxs@users.noreply.github.com`（姓名 `cropxs`），禁止用真实邮箱；提交前确认 GitHub 设置里 “Keep my email addresses private” 已打开，提交后必须验证作者邮箱是匿名地址。禁止在仓库里写真实邮箱、真实姓名和其他账号名。详见 `UPSTREAM-SYNC.md` 的隐私红线一节。**
> - `main` 是干净的上游快照，没有二改；**真正的二改在 `feature/reader-memory-skip-toolbar` 分支**（阅读器工具栏、Webtoon 内存与跳章，19 提交、16 个文件），不要在 `main` 上改二改代码。
> - 标准步骤：`git fetch upstream` → `main` fast-forward 合并上游 → 二改分支 `git rebase main` → 验证 → `git push --force-with-lease`（禁止 `--force`）。冲突拿不准就停下来问用户，不要删二改代码。

<!-- END CROPS-UPSTREAM-SYNC -->

# Aidoku

A free and open source manga reading application for iOS, iPadOS, and macOS.

<p>
	<img src="https://raw.githubusercontent.com/Aidoku/Website/refs/heads/main/static/images/library-noframe.png" width="25%" alt="Library">
	<img src="https://raw.githubusercontent.com/Aidoku/Website/refs/heads/main/static/images/source-noframe.png" width="25%" alt="Source">
	<img src="https://raw.githubusercontent.com/Aidoku/Website/refs/heads/main/static/images/reader-noframe.png" width="25%" alt="Reader">
</p>

## Features

- No ads
- Local file reading (CBZ)
- Built-in reading service providers (Komga, Kavita, Suwayomi)
- WASM external source system
- Downloads
- Tracker integration (AniList, MyAnimeList, etc.)
- OCR dictionary lookup

## Installation

For detailed installation instructions, check out [the website](https://aidoku.app).

### TestFlight

To join the TestFlight, you will need to join the [Aidoku Discord](https://discord.gg/kh2PYT8V8d).

### AltStore

We have an AltStore repo that contains the latest releases ipa. You can copy the [direct source URL](https://raw.githubusercontent.com/Aidoku/Aidoku/altstore/apps.json) and paste it into AltStore. Note that AltStore PAL is not supported.

### Manual Installation

The latest ipa file will always be available from the [releases page](https://github.com/Aidoku/Aidoku/releases). Nightly ipas are also built on each commit, but it's not recommended to use these since they may have in-progress changes that could cause issues when updating later.

## Contributing

Aidoku is still in a beta phase, and there are a lot of planned features and fixes. If you're interested in contributing, I'd first recommend checking with me on [Discord](https://discord.gg/kh2PYT8V8d) in the app development channel.

This repo (excluding translations) is licensed under [GPLv3](https://github.com/Aidoku/Aidoku/blob/main/LICENSE), but contributors must also sign the project [CLA](https://gist.github.com/Skittyblock/893952ff23f0df0e5cd02abbaddc2be9). Essentially, this just gives me (Skittyblock) the ability to distribute Aidoku via TestFlight/the App Store, but others must obtain an exception from me in order to do the same. Otherwise, GPLv3 applies and this code can be used freely as long as the modified source code is made available.

### Translations

Interested in translating Aidoku? We use [Weblate](https://hosted.weblate.org/engage/aidoku/) to crowdsource translations, so anyone can create an account and contribute!

Translations are licensed separately from the app code, under [Apache 2.0](https://spdx.org/licenses/Apache-2.0.html).
