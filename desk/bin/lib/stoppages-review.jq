# Only the private branch can print a cause. The public branch uses dates,
# an integer count, and reference numbers already constrained by the CLI.
[.causes[] | select(.count >= 2 or
  ($threshold != "" and .idle_seconds > (($threshold | tonumber) * 3600))) | .cause] as $candidates
| ($fixes | split("\n") | map(select(length > 0) | split("="))) as $links
| if $tick == 0 then
    $candidates[] | "Review for a fix: " + .
  elif ($candidates - ($links | map(.[0])) | length) != 0 then
    error("A flagged cause still needs a same-repository fix issue. See the private review.")
  elif (($links | map(.[0])) - [.causes[].cause] | length) != 0 then
    error("A fix refers to a cause outside this review.")
  else
    ($links | map(.[1]) | unique) as $refs
    | "- [x] \(.from) to \(.to) reviewed · \(.total) \(if .total == 1 then "entry" else "entries" end)"
    + (if ($refs | length) > 0 then " · " + ($refs | join(", ")) else "" end)
  end
