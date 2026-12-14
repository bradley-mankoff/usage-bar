#!/bin/bash
# Installs UsageBar through bar-kit's shared installer: it builds the app, installs it as
# ~/Applications/UsageBar.app, loads the login job that opens it at login and restarts it after
# a crash, and copies usage-bar-snapshot and usage-bar-config into ~/.local/bin. The installer
# comes from the bar-kit checkout SwiftPM resolves for this package, so this script copies
# nothing itself.
set -euo pipefail
cd "$(dirname "$0")"
checkout=$(pwd)

swift package resolve
sh .build/checkouts/bar-kit/scripts/install-bar.sh UsageBar com.bradley-mankoff.usagebar "$checkout" \
	--command usage-bar-snapshot --command usage-bar-config
