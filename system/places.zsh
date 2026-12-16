# Places: $AGENT_HOME, $KB, $KB_PRIVATE and the named dirs ~dot ~ah ~kb ~kbp ~code (cd ~kb, nvim ~dot/zsh)

# the same clone the agent-home module and cc use; a value already set (the Claude hook) wins
if [[ -z $AGENT_HOME && -r $DOTFILES/agent-home/resolve.sh ]]; then
  source $DOTFILES/agent-home/resolve.sh
  _places_ah=$(agent_home_resolve)
  agent_home_is_clone $_places_ah && export AGENT_HOME=$_places_ah
  unset _places_ah _ahr_root
  unfunction agent_home_is_clone agent_home_sibling_dir agent_home_resolve
fi

if [[ -d $AGENT_HOME/kb ]]; then
  export KB=${KB:-$AGENT_HOME/kb}
  [[ -d $AGENT_HOME/kb/private ]] && export KB_PRIVATE=${KB_PRIVATE:-$AGENT_HOME/kb/private}
fi

# The one table of places: name, path, description. system/completion.zsh offers
# the described names after "~<TAB>", from _places_described.
_places_table=(
  dot  "$DOTFILES"    'dotfiles repo'
  ah   "$AGENT_HOME"  'agent-home clone'
  kb   "$KB"          'knowledge base'
  kbp  "$KB_PRIVATE"  'private knowledge base'
  code "$PROJECTS"    "projects (${PROJECTS/#$HOME/~})"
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
