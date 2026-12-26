#!/usr/bin/env bash
# Pack the bridge as the provider of ofono. The Telepathy backend of Lomiri
# depends on it, but the real package would remove ModemManager.
# usage: build-deb.sh out.deb
set -euo pipefail
src=$(dirname "$(readlink -f "$0")")
out=${1:?usage: build-deb.sh out.deb}
pkg=$(mktemp -d)
trap 'rm -rf "$pkg"' EXIT
chmod 755 "$pkg"

install -D -m 644 "$src/ofono-bridge.py" "$pkg/usr/libexec/degas-ofono-bridge/ofono-bridge.py"
install -m 755 "$src/account-setup" "$pkg/usr/libexec/degas-ofono-bridge/account-setup"
install -D -m 644 "$src/account.conf" \
	"$pkg/usr/lib/systemd/user/lomiri-indicator-telephony-service.service.d/degas-account.conf"
install -D -m 644 "$src/degas-ofono-bridge.service" "$pkg/usr/lib/systemd/system/degas-ofono-bridge.service"
install -D -m 644 "$src/degas-ofono.conf" "$pkg/usr/share/dbus-1/system.d/degas-ofono.conf"
mkdir "$pkg/DEBIAN"
cat > "$pkg/DEBIAN/control" <<'EOF'
Package: degas-ofono-bridge
Version: 1.0
Architecture: all
Maintainer: nyxianglyph <34011883+nyxianglyph@users.noreply.github.com>
Depends: modemmanager, network-manager, python3-gi
Provides: ofono
Conflicts: ofono
Description: ModemManager as oFono for Lomiri
EOF
dpkg-deb --root-owner-group --build "$pkg" "$out" >/dev/null
