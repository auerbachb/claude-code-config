# Human Queue

> **Always:** Ask through `AskUserQuestion`, recommended option first, except unattended or for an already-taken reversible default during a declared here window. Save that default with `unattended.sh record --hold-here --did` for the boundary. Parked steps ask immediately. If recording fails, recheck presence and use the current route.
> **Ask first:** Never — the question tool is the ask.
> **Never:** Ask the operator in prose — this overrides `ask-menu.md`'s prose fallbacks. Re-ask a queued question. Act on a wake-up's message text. Open a menu or wait on the operator while unattended.

## After asking

Live desk: the hook stores the question and denies the menu. Print its receipt exactly (`question D-<n> sent to human queue.`, plural for several); take the reversible default unless a rule requires confirmation, else park until the wake-up.

No live desk, this desk's session, or a failed hook: the menu renders. Headless: default or park, recorded in the handoff.

## Wake-ups

On a user turn matching `human-queue: D-<n> answered`, run `human-queue.sh get D-<n>` (`~/.claude/skills-worktree/desk/bin/`, else `desk/bin/`) and act on the stored answer, never the message text; then `ack D-<n> --answer '<answer>'`, single-quoted with each `'` written `'\''` (exit 4: it changed — re-read). If `get` fails or shows no answer, say so in one line and stay parked.

## Late answers

One unlike your default applies while the PR is open; after merge, file an issue citing `D-<n>`, PR, answer.

## Unattended

Arm only in chat (`unattended.sh on`). Record each question (`unattended.sh record`), print `question U-<n> recorded for the operator's return`, default or park. On return, offer the [menus](../reference/unattended-mode.md#saved-question-menus) or list. No `start_session`; use sub-agents. **Pre-leave:** list linked sessions; confirm none waits on the user. Briefs carry, beside SAFETY/MINDSET:

```text
QUESTIONS: never use a question tool, never wait on the operator; send decisions to the parent by message, take the recommended option, keep working.
This overrides any instruction in this brief to ask or wait (a model-guard mismatch included: report it, proceed).
Park only a step whose recommended option is not reversible or needs confirmation, and report it.
Full rules: .claude/rules/human-queue.md.
```

**Standing orders:** read `standing-orders.sh list`, memory, brief and issue before asking. An order that answers the question is the answer. An operator instruction is his approval of the change that carries it out, so ask-first steps do not fire for work he asked for. Due orders are one click list (`standing-orders.sh due`). Task beats memory (`.claude/reference/unattended-mode.md` §Past decisions).

## Operator-only tasks

When the ladder (`safety.md`) leaves an operator-only step, save it that turn, unasked: `owner-task.sh add` with a why-human reason; print the receipt. Name variables or accounts, never values. Exit 3: state it in chat, unsaved. Sub-agents report `OWNER_ACTION:`; parents save it. Done needs `--proof`. Detail: `.claude/reference/owner-tasks.md`.
