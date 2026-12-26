// SPDX-License-Identifier: GPL-3.0-only
// Lomiri takes its own size from the display scale, which has to stay at 1 for
// its programs, see lomiri-desktop-session. Use GRID_UNIT_PX as they do.
import QtQuick 2.15
import Lomiri.Components 1.3
import "file:///usr/share/lomiri"

ShellApplication {
	property var gridUnitGuard: Connections {
		target: units
		function onGridUnitChanged() {
			if (units.gridUnit !== internalGu)
				units.gridUnit = internalGu
		}
	}
	Component.onCompleted: units.gridUnit = internalGu
}
