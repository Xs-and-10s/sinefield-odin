# Sourced by the build scripts. Warns (doesn't fail) when odin is older than
# the release this project targets. dev-2026-12 is the new-ABI release.
MIN_ODIN="dev-2026-12"
odin_version_check() {
	local v
	v="$("$1" version 2>/dev/null | grep -oE 'dev-[0-9]{4}-[0-9]{2}' | head -n1 || true)"
	if [[ -z "$v" ]]; then
		echo "warning: couldn't read the odin version; this project targets $MIN_ODIN or newer" >&2
	elif [[ "$v" < "$MIN_ODIN" ]]; then
		echo "warning: odin is $v; this project targets $MIN_ODIN or newer (the new ABI)." >&2
		echo "warning: it may still build, but upgrade from https://github.com/odin-lang/Odin/releases" >&2
	fi
}
