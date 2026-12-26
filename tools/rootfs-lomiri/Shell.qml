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

	// The first 16 pixels at the left are not visible: center the icons of the
	// launcher in the rest of it, and keep the logo out of the round corner.
	// The launcher is turned by 180 degrees, so this moves them right and up
	onObjectAdded: (index, screen) => {
		const logo = find(screen.contentItem, "dashItem")
		const icons = find(screen.contentItem, "launcherListView")
		if (!logo || !icons) {
			console.warn("Shell.qml: the launcher has changed")
			return
		}
		logo.anchors.horizontalCenterOffset = -8
		logo.anchors.verticalCenterOffset = 6
		icons.anchors.leftMargin = -8
		icons.anchors.rightMargin = 8
	}
}
