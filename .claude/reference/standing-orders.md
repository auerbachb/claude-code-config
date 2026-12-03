# Standing orders

Issue #2427. A decision the operator already gave, stored once per project so later sessions do not ask it again.

The record is `~/.claude/standing-orders.json` (override `CLAUDE_STANDING_ORDERS_FILE`), keyed by `owner/name`. It is on the machine, shared by every session and sub-agent of that project. It is not committed. A register inside some other repository is that repository's own copy; this file is the one the question-tool hook reads.

## Record

`standing-orders.sh add --decision TEXT [--match PHRASE] [--days N]`

- `decision` is the order, in the operator's words.
- `match` is the phrase a repeated question would contain. When omitted, the decision text is the phrase.
- Normalization is lowercase, and every run of characters that are not letters or digits becomes one space. A phrase shorter than 12 characters after that is stored and listed, and the hook does not match it.
- Reassessment defaults to 30 days (`--days`).

`list` shows active orders. `list --all` includes retired ones. `keep SO-n` starts another reassessment window. `retire SO-n` drops the order.

## The hook

`standing-order-guard.sh` is a PreToolUse hook on `AskUserQuestion`. It denies the call when any question contains an active order's phrase, and names the order. Due orders still match: reassessment does not cancel the decision. The exact reassessment question, `These standing orders are due. Tick each one that should stay.`, is exempt, so the click list can open. Option labels are not matched. A missing file, an unknown repo, or a broken read fails open.

The capture hook runs too. A deny does not stop it, so `desk/hooks/capture.py` queues nothing from a call that contains an answered question. The questions that order does not answer are asked again on their own.

## One click list

`standing-order-due.sh` runs on SessionStart. When any active order is due, it tells the session to ask exactly one `AskUserQuestion` with `multiSelect: true`, one option per order (`Keep SO-n: …`), and to `keep` the ticked ids and `retire` the rest. `standing-orders.sh due --click` prints that instruction.

## Approval

An instruction from the operator is his approval of the change that carries it out. Ask-first steps do not fire for work he asked for (`.claude/rules/human-queue.md`).
