# Places: $MNEMOSYNE_HOME (and $AGENT_HOME, same path), $KB, $KB_PRIVATE and the named dirs ~dot ~mn ~kb ~kbp ~code (cd ~kb, nvim ~dot/zsh)

# the clone the mnemosyne module and cc use; a value already set wins: MNEMOSYNE_HOME, else AGENT_HOME
# (the Claude hook sets both). Both are exported, to the same path, while AGENT_HOME is still read.
if [[ -z $MNEMOSYNE_HOME && -n $AGENT_HOME ]]; then
  MNEMOSYNE_HOME=$AGENT_HOME
elif [[ -z $MNEMOSYNE_HOME && -r $DOTFILES/mnemosyne/resolve.sh ]]; then
  source $DOTFILES/mnemosyne/resolve.sh
  _places_mn=$(mnemosyne_resolve)
  mnemosyne_is_clone $_places_mn && MNEMOSYNE_HOME=$_places_mn
  unset _places_mn
  unfunction mnemosyne_is_clone mnemosyne_is_renamed mnemosyne_alias_root mnemosyne_sibling_dir mnemosyne_resolve
fi
if [[ -n $MNEMOSYNE_HOME ]]; then
  export MNEMOSYNE_HOME AGENT_HOME=$MNEMOSYNE_HOME
fi

if [[ -d $MNEMOSYNE_HOME/kb ]]; then
  export KB=${KB:-$MNEMOSYNE_HOME/kb}
  [[ -d $MNEMOSYNE_HOME/kb/private ]] && export KB_PRIVATE=${KB_PRIVATE:-$MNEMOSYNE_HOME/kb/private}
fi

# The one table of places: name, path, description. system/completion.zsh offers
# the described names after "~<TAB>", from _places_described.
_places_table=(
  dot  "$DOTFILES"        'dotfiles repo'
  mn   "$MNEMOSYNE_HOME"  'mnemosyne clone'
  kb   "$KB"              'knowledge base'
  kbp  "$KB_PRIVATE"      'private knowledge base'
  code "$PROJECTS"        "projects (${PROJECTS/#$HOME/~})"
)

# hash -d takes the path as is: only for dirs that exist; only those are described
typeset -gA _places_described
_places_described=()
for _places_name _places_dir _places_desc in "${_places_table[@]}"; do
  [[ -d $_places_dir ]] || continue
  hash -d $_places_name=$_places_dir
  _places_described[$_places_name]=$_places_desc
done
unset _places_table _places_name _places_dir _places_desc

# ~ah: the legacy name of ~mn, kept undescribed (no completion) until a later cleanup removes it
[[ -d $MNEMOSYNE_HOME ]] && hash -d ah=$MNEMOSYNE_HOME
