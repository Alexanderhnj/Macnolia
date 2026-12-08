#!/bin/zsh
# Lists, then removes, the build leftovers that Macnolia's own tooling creates, and only those:
#   - the Release build folder Tools/install.sh uses (~/Library/Developer/Macnolia)
#   - Xcode DerivedData folders for this project (Macnolia-*)
#   - SwiftPM .build folders inside Packages/ and a root .build
#   - half-finished install stages (/Applications/.Macnolia-install.*)
# Nothing else is touched. The installed /Applications/Macnolia.app stays.
#
#   Tools/clean.sh          show what would go, and its size
#   Tools/clean.sh --yes    remove it
set -euo pipefail
ROOT=${0:A:h:h}
setopt null_glob
targets=(
  $HOME/Library/Developer/Macnolia
  $HOME/Library/Developer/Xcode/DerivedData/Macnolia-*
  $ROOT/.build
  $ROOT/Packages/*/.build
  /Applications/.Macnolia-install.*
  $HOME/Applications/.Macnolia-install.*
)
found=()
for t in $targets; do [[ -e $t ]] && found+=$t; done
if (( ${#found} == 0 )); then echo "Nothing to clean."; exit 0; fi
du -sh $found
if [[ ${1:-} == --yes ]]; then
  rm -rf $found
  echo "Removed ${#found} item(s)."
else
  echo "Run with --yes to remove these."
fi
