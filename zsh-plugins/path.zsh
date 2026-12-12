# starship is installed into ~/.local/bin on Linux, and prompt.zsh looks for it
# before zshrc adds that directory to PATH
if [[ -d $HOME/.local/bin && :$PATH: != *:$HOME/.local/bin:* ]]
then
  export PATH="$HOME/.local/bin:$PATH"
fi
