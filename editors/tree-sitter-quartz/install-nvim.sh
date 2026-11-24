#!/bin/sh
# Install the Quartz tree-sitter parser and queries into Neovim's site directory (no config changes):
# the parser is built there; queries, ftdetect and ftplugin are symlinks back to this directory.
set -e
here=$(cd "$(dirname "$0")" && pwd)
site=${XDG_DATA_HOME:-$HOME/.local/share}/nvim/site
mkdir -p "$site/parser" "$site/queries" "$site/ftdetect" "$site/ftplugin"
(cd "$here" && tree-sitter generate && tree-sitter build -o "$site/parser/quartz.so" .)
ln -sfn "$here/queries" "$site/queries/quartz"
ln -sf "$here/nvim/ftdetect/quartz.lua" "$site/ftdetect/quartz.lua"
ln -sf "$here/nvim/ftplugin/quartz.lua" "$site/ftplugin/quartz.lua"
echo "installed: $site/parser/quartz.so, queries/quartz, ftdetect + ftplugin quartz.lua"
