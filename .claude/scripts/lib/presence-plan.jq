# Input is one ordered list of eligible GitHub issue rows. A label supplies an
# earliest expected decision, in minutes. An undated decision is due immediately.
def minutes:
  [.labels[].name | ascii_downcase |
    if . == "needs-operator" then 0
    elif test("^needs-operator:[0-9]{1,6}m$") then ltrimstr("needs-operator:") | rtrimstr("m") | tonumber
    elif startswith("needs-operator:") then 0
    else empty end] | min;

if length != 1 or (.[0] | type) != "array" then error("expected one candidate array") else .[0] end
| if any(.[]; (.number | type != "number" or . < 1 or floor != .) or
              (.labels | type != "array" or any(.[]; (.name | type) != "string"))) or
     ([.[].number] | length != (unique | length)) then error("invalid or repeated issue row") else . end
| (if $window.away then "away" elif $window.here_window != null then "here" else "unset" end) as $mode
| map(.number as $n | minutes as $m |
      {id: ($n | tostring), due: ($m != null and
        ($window.lapsed or $window.remaining_seconds == null or $m * 60 < $window.remaining_seconds))}) as $rows
| [$rows[] | select(.due) | .id] as $due
| [$rows[] | select(.due | not) | .id] as $free
| if $mode == "unset" then {ready: [$rows[].id], deferred: [], reason: null}
  elif $mode == "here" then {ready: ($due + $free), deferred: [],
    reason: (if ($due|length) > 0 then "operator decision due during here window" else null end)}
  elif ($free|length) > 0 then {ready: $free, deferred: $due,
    reason: "autonomous through away window"}
  elif $complete and ($due|length) > 0 then {ready: $due[:1], deferred: $due[1:],
    reason: "no eligible autonomous alternative in scope; operator decision due while away"}
  else {ready: [], deferred: $due, reason: null} end
| . + {mode: $mode}
