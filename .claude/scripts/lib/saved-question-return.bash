# Included by presence.sh and unattended.sh. Build the state guards for an explicit
# here/off declaration from the same snapshot that determines whether it ends an absence.
saved_question_return_args() {
  local record away ps pt pu ua ut uu
  SAVED_RETURN_ARGS=()
  record='[{}]'
  if [ -f "$STATE_FILE" ]; then
    record=$("$JQ" -cs '.' "$STATE_FILE") || return 1
  fi
  record=$(printf '%s' "$record" | "$JQ" -L "$LIB_DIR" -er --argjson n "$(now)" '
    include "presence-decision";
    [strict_away($n), .[0].presence.state, .[0].presence.declared_epoch,
     .[0].presence.until_epoch, .[0].unattended.active,
     .[0].unattended.since_epoch, .[0].unattended.until_epoch] | map(tojson) | @tsv') || return 1
  IFS="$(printf '\t')" read -r away ps pt pu ua ut uu <<<"$record"
  SAVED_RETURN_ARGS=(--expect-at ".presence.state" "$ps" --expect-at ".presence.declared_epoch" "$pt"
    --expect-at ".presence.until_epoch" "$pu" --expect-at ".unattended.active" "$ua"
    --expect-at ".unattended.since_epoch" "$ut" --expect-at ".unattended.until_epoch" "$uu")
  if [ "$away" = true ]; then
    SAVED_RETURN_ARGS+=(--set ".unattended.menu_return=$(saved_question_return_id)")
  fi
  SAVED_RETURN_ACTIVE=$ua
}

# Unlike the wall-clock timestamp this changes across two returns in the same second.
saved_question_return_id() { printf 'return-%s-%s-%s-%s' "$(now)" "$$" "$RANDOM" "$RANDOM"; }
