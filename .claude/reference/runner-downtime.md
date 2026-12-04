# Planned runner downtime

A live pause can send one GitHub event for the self-hosted runners on this Mac. Each machine keeps its own settings, generation counter and outstanding receipt in `~/.claude/runner-downtime/`. Setup and worktree updates never copy these files. Resolve `runner-downtime.py` and `window-plan.sh` from the installed `~/.claude/skills-worktree/.claude/scripts/` or `~/.claude/scripts/`; do not execute helpers from the active project.

## Pause

1. Only the thread processing the operator's own pause runs this preflight. Close its launch gate before opening a menu. Zero runway, an expired deadline, a pause relay, quota park, or ordinary away declaration makes no request. Use an explicit statement that this machine is going down on the live initiating thread if invoked from another skill. A scheduled planning deadline on its own is insufficient.
2. Within the existing runway, run `runner-downtime.py status --source operator --choice "$RUNNER_CHOICE" --deadline "$T_END"`. A parse error or missing helper skips this optional step. `--runners-down` sets the choice to `send`; `--no-runners-down` sets it to `skip`. With neither flag use `default`. Follow the JSON decision:
   - `ask-default`: ask **Should future pauses signal runner downtime?** Offer **On by default, with a skip flag**, **Ask each time**, **Off by default, with an opt-in flag**, and Other. Persist only a clear choice with `runner-downtime.py preference on|ask|off` and reread status. Dismissal leaves the choice unset and skips this pause.
   - `ask`: ask **Are this Mac’s runners going offline?** Offer **Send the signal** and **Skip this pause**. Only Send continues.
   - `skip`: continue the pause. `send`: proceed with enrollment and return time.
3. If `registered` is false, ask once for this Mac's local name, the approved controller repository and the exact registered runner names in each participating repository. Show the proposed map and accept the operator's corrections. Save the confirmed map with `runner-downtime.py identity MACHINE OWNER/CONTROLLER '{"owner/repo":["registered-name"]}'`, passing values as arguments. Never import another Mac's file or infer names from a checkout or hostname. If the operator skips this setup, leave it for another pause.
4. Reuse a supplied or stored return as described below. Otherwise ask once **When will you be back?** Offer **Don't know** and a free-text clock time or duration. Keep the pause scope/runway and missing return in the existing attended round where possible. Unknown or dismissed return time sends JSON null. At zero runway, skip both the menu and the GitHub request.
5. Before wind-down or cross-thread dispatch, run `runner-downtime.py down --deadline "$T_END" --return-epoch "$RETURN"` with Unix seconds or `unknown`. Print its one-line result in Step 8. The helper waits at most eight seconds and stops attempting writes at the remaining runway. An unverified repository, unreachable GitHub or incomplete setup never blocks the pause. “Sent” means GitHub accepted a repository-dispatch event. It does not attest that a consumer has finished handling it.

## Return time

For a time supplied in chat, use the installed `window-plan.sh --window "<supported clock time or duration>" --next-occurrence --stall-margin 0` and read its `deadline_epoch`. Preserve the stated day. Pass “tomorrow at 9 AM” as `until tomorrow 9:00 AM`. Use `--next-occurrence` alone only for an undated clock time. Times follow Eastern calendar rules. If an explicitly dated return cannot be represented, retain an explicitly confirmed UTC epoch or ask for clarification. A return volunteered during an explicit `/leave-by` declaration is saved as `.leave.return_epoch` alongside that declaration. An active, unambiguous future leave return or an effective timed away presence supplies the preflight's `return_epoch`. The leave deadline itself is the time **of departure**. Never substitute it for the operator's return.

## Return

For a live `/go-on`, `/pause-resume` or `/back`, call the installed `runner-downtime.py back` once before an empty-board or no-work exit. Show its output when nonempty. Duplicate calls, including delegated resumes, are harmless. Read-only `/go-on` listings, automatic resume probes, and background relays do not imply an operator return.

The SessionStart hook checks for a receipt under the same lock as the sender, so a return during publication waits for the receipt. An uninitialized machine skips the hook. On macOS it compares the boot-session UUID and last kernel wake time with the values saved before publishing. An ordinary new agent session during the same pre-sleep interval leaves the signal intact. A genuine wake or reboot clears it on the first later session start, including when the operator opens no resume command. A failure leaves the receipt for the next session start or explicit return. No background timer, login installation or physical wake is needed to test the integration.

## Consumer opt-in contract

This is a proposed v1 adapter for repositories choosing to implement it. The five issues referenced by [the harness request](https://github.com/auerbachb/claude-code-config/issues/2794) describe desired behavior. A linked issue alone does not enroll its repository.

A consumer places `.github/runner-downtime.json` on its default branch after installing a working consumer. For example:

```json
{"schema":"runner-downtime/v1","controller":"example/ci-control"}
```

The operator-confirmed controller publishes that same file with `"accepts_dispatch":true` after installing the `repository_dispatch` listener. Every enrolled repo points at that one controller. The harness reads these markers, excludes missing or mismatched consumers, and POSTs to `/repos/OWNER/CONTROLLER/dispatches` once for the verified subset. No workflow dispatch, issue, label, variable or credentials are created on other repos. The operator's existing GitHub CLI login needs read access to the manifests and permission to dispatch to the controller.

```json
{
  "event_type":"runner_downtime_v1",
  "client_payload":{
    "schema":"runner-downtime/v1","action":"down","machine":"m2-air",
    "generation":1800000000000000,"runners":{"example/app":["m2-app"]},
    "starts_at":"2027-01-15T08:00:00Z","returns_at":null
  }
}
```

The controller authenticates the sender and verifies enrolled machine/runner pairs against its own registrations. It stores the highest generation and action per machine. `back` carries the exact same identity, generation, registered runners, start and return. Within one generation `back` is terminal (even when received first); older generations and repeated events do nothing. Consumers must implement this before opting in. These rules prevent an old clear, a duplicated delivery, or an ambiguous network timeout from overriding a newer outage. The private receipt is committed before sending. An uncertain down retries with the same generation. A return can clear an uncertain send. Once a return has been attempted, a new pause uses a later generation even if GitHub lost the return acknowledgement. A pending receipt pins the machine and controller until it clears.

**Consumer workflows own retry** at the stated return time and when eligible runners come back, checking actual availability, deduplicating deferred jobs and alerting once for an overdue return. The harness neither reruns jobs nor spends hosted-runner time.
