#!/usr/bin/env bash

WINEPREFIX="$HOME/.local/share/wineprefixes/veonida-gui" \
	WINEDEBUG=-all WINEESYNC=1 WINEFSYNC=1 \
	wine ./zig-out/bin/veonida-gui.exe
