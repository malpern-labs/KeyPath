# gh api --paginate returns one array per page, newest status first.
# A SHA has a single publication attempt. Never replace or ignore a failure.
if length == 0 or any(.[]; type != "array") then error("missing status history") end
| add
| map(select(.context == "keypath/codex-review" and .creator.id == 290917))
| if length == 0 then (if $required then "missing" else "absent" end)
  elif ($required | not) then "blocked"
  elif any(.[]; .description != ("Codex review from " + $base)) then "blocked"
  elif map(.state) == ["pending"] then "pending"
  elif map(.state) == ["success", "pending"] then "success"
  else "blocked" end
