# "~<TAB>" lists the named directories from places.zsh with their descriptions

# the stock _tilde with the described places added; it lists the rest of the
# named directories without them, so no place shows twice
_places_tilde() {
  [[ -n $compstate[quote] ]] && return 1

  local expl suf name ret=1
  local -a placed described others

  if [[ $SUFFIX = */* ]]; then
    ISUFFIX="/${SUFFIX#*/}$ISUFFIX"
    SUFFIX="${SUFFIX%%/*}"
    suf=(-S '')
  else
    suf=(-qS/)
  fi

  # only the places still hashed (the user can unhash one)
  for name in ${(k)_places_described}; do
    (( ${+nameddirs[$name]} )) || continue
    placed+=($name)
    described+=("$name:$_places_described[$name]")
  done
  others=(${(k)nameddirs:|placed})

  _tags users named-directories directory-stack

  while _tags; do
    _requested users && _users "$suf[@]" "$@" && ret=0

    _describe -t named-directories 'place' described "$suf[@]" "$@" && ret=0
    _requested named-directories expl 'named directory' \
        compadd "$suf[@]" "$@" -a others && ret=0

    _requested directory-stack && _directory_stack "$suf[@]" && ret=0

    (( ret )) || return 0
  done

  return ret
}

if (( ${#_places_described} )); then
  compdef _places_tilde -tilde-
fi
