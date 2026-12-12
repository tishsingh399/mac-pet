#!/bin/zsh
# Claude Code hook → MacPet. Usage: macpet-hook.sh done|waiting|working|error
# Fires only if MacPet is running, in the background, without stealing focus.
pgrep -xq MacPet || exit 0
open -g "macpet://$1" 2>/dev/null &
exit 0
