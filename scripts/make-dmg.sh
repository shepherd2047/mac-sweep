#!/bin/zsh
# Builds dist/MacSweep.app and packages it into dist/MacSweep.dmg (drag-to-Applications layout).
set -euo pipefail
cd "${0:A:h}/.."

./scripts/build-app.sh
STAGE=$(mktemp -d)
trap 'rm -rf $STAGE' EXIT
cp -R dist/MacSweep.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f dist/MacSweep.dmg
hdiutil create -volname MacSweep -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov dist/MacSweep.dmg 2>/dev/null >/dev/null
echo "built dist/MacSweep.dmg ($(du -h dist/MacSweep.dmg | cut -f1))"
