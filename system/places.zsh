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

# hash -d takes the path as is: only for dirs that exist
_places_hash() {
  [[ -d $2 ]] && hash -d $1=$2
}
_places_hash dot $DOTFILES
_places_hash ah $AGENT_HOME
_places_hash kb $KB
_places_hash kbp $KB_PRIVATE
_places_hash code $PROJECTS
unfunction _places_hash
