#!/bin/sh
# Only run on disposable GitHub-hosted Macs. Never change a developer's Tap.
set -eu
test "${GITHUB_ACTIONS:-}" = true
test "${RUNNER_ENVIRONMENT:-}" = github-hosted
test "$(uname -m)" = arm64
test ! -e /Applications/Nomoo.app
cli="$(brew --prefix)/bin/nomoo"
test ! -e "$cli"
test ! -L "$cli"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_INSTALL_CLEANUP=1
tap=yunie9/tap
cask=$tap/nomoo
brew tap "$tap"
if brew help trust >/dev/null 2>&1; then brew trust --cask "$cask"; fi
cd "$(brew --repository "$tap")"
change=$(python3 -I "$GITHUB_WORKSPACE/scripts/distribute.py" check "$TAG" "$RUNNER_TEMP/assets")
unset GH_TOKEN
if [ "$change" = update ] && [ -f Casks/nomoo.rb ]; then
    brew install --cask "$cask"
    operation=upgrade
else
    operation=install
fi
mkdir -p Casks
cp "$RUNNER_TEMP/assets/nomoo.rb" Casks/nomoo.rb
brew "$operation" --cask "$cask"
app=/Applications/Nomoo.app
# Ad-hoc downloads may need interactive approval. Keep quarantine intact.
# The signing job runs --version. Here verify the installed link and signed bytes.
test -L "$cli"
test "$cli" -ef "$app/Contents/Helpers/nomoo"
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "${TAG#v}"
cmp "$app/Contents/Resources/BuildInfo.txt" "$RUNNER_TEMP/assets/BuildInfo.txt"
codesign --verify --deep --strict "$app"
brew uninstall --cask "$cask"
test ! -e "$app"
test ! -L "$cli"
test ! -e "$cli"
