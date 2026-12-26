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

	function find(item, name) {
		if (item.objectName === name)
			return item
		for (let i = 0; i < item.children.length; i++) {
			const found = find(item.children[i], name)
			if (found)
				return found
		}
		return null
	}

	// The round corner of the screen would cover the home button
	onObjectAdded: (index, screen) => {
		const launcher = find(screen.contentItem, "launcher")
		if (launcher)
			launcher.anchors.bottomMargin = 1.5 * internalGu
		else
			console.warn("Shell.qml: no launcher found")
	}
}
