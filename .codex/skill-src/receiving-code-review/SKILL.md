---
name: receiving-code-review
description: Evaluate review feedback against the code under review. Use for a human or bot finding, a possibly stale suggestion, or conflicting reviews that need an evidence-based disposition.
---

Read the complete finding as a claim about behavior. Identify the reviewed commit, affected caller or input, expected result and actual result. Open the cited code and trace the relevant caller, sibling implementation or test. Use read-only inspection of the checkout or supplied PR evidence. When the checkout differs from the reviewed revision, identify the difference before judging the claim.

Give each finding a disposition in this chat.

- **Valid.** Name the failing case, point to the current line or test, and describe the smallest change that preserves existing callers. Evaluate the suggested fix separately from the defect.
- **Decline or already fixed.** Show the guard, supported behavior or later change that disproves the claim or makes it stale. A clean review badge or a reviewer's confidence alone cannot establish this.
- **Unverified.** Name the missing revision, caller or evidence and the check that would settle it. For conflicting reviews, trace the consequences of each suggestion on the same input.

Keep replies to reviewers as drafts in the chat. This pilot ends with the judgment and proposed action. It leaves code, PR discussions, review requests and thread resolution untouched.

Adapted from this repository’s Claude receiving-code-review skill, which credits [obra/superpowers at b36e0829](https://github.com/obra/superpowers/blob/b36e0829/skills/receiving-code-review/SKILL.md).
