# Stage the rescue-default-env U-Boot patch (v0.8 design section 3.4) into
# the userpatches overlay for the 2017.09 tree only: v5 carries the same
# contract as series patches 0012/0013 in the build repo's
# patch/u-boot/u-boot-seeed/rockchip-v5/ (all boards, no staging).

# Copy a U-Boot patch from patches/ into the userpatches overlay.
function ota_stage_uboot_patch() {
	local patch_name="$1"
	local extension_common_root patch_src
	local boot_patch_dir target_dir

	extension_common_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
	patch_src="${extension_common_root}/patches/${patch_name}"

	[[ -f "${patch_src}" ]] ||
		exit_with_error "seeed-ota" "U-Boot patch missing: ${patch_src}"

	# BOOTPATCHDIR is a space-separated list; the base family dir comes first.
	boot_patch_dir="${BOOTPATCHDIR%% *}"
	target_dir="${USERPATCHES_PATH}/u-boot/${boot_patch_dir}"

	mkdir -p "${target_dir}"
	cp -f "${patch_src}" "${target_dir}/${patch_name}"
	display_alert "seeed-ota" "staged ${patch_name} -> ${target_dir}" "info"
}

# v5 lineage: BRANCH=vendor-next + rockchip-linux/u-boot (branch:v5; the
# URL lives in BOOTSOURCE, not BOOTBRANCH). Both are final at this point.
function rk_uboot_source_is_v5() {
	[[ "${BRANCH:-}" == "vendor-next" &&
		"${BOOTSOURCE:-}" == *rockchip-linux/u-boot* ]] || return 1
	# Env on BLK needs the v5 env driver; the bare repo's per-board ref
	# survives cold caches where the worktree does not.
	local bare_git="${SRC}/cache/git-bare/u-boot"
	git -C "${bare_git}" cat-file -e "u-boot-${BRANCH}-${BOARD}:env/blk.c" 2> /dev/null ||
		[[ -f "${SRC}/cache/sources/u-boot-worktree/u-boot-rockchip64/v5/env/blk.c" ]] ||
		exit_with_error "seeed-ota" "vendor-next u-boot tree has no env/blk.c — worktree layout changed?"
	return 0
}

# Numeric prefix is load-bearing: plain-name hooks would sort BEFORE
# seeed_vendor_next_uboot (the hook that flips BOOTPATCHDIR to the v5 dir)
# and stage into the legacy dir. 800 sorts after 500-defaults and it.
# v5 needs nothing staged (series 0012/0013 cover it).
function post_family_config__800_seeed_ota_stage_uboot_rescue_default_env() {
	rk_uboot_source_is_v5 && return 0
	ota_stage_uboot_patch "seeed-ota-rescue-default-env.patch"
}

# v5: env/blk.c already implements the redundant protocol behind
# SYS_REDUNDAND_ENVIRONMENT; defconfig keys replace this patch.
function post_family_config__801_seeed_ota_stage_uboot_redundant_env() {
	rk_uboot_source_is_v5 && return 0
	ota_stage_uboot_patch "seeed-uboot-redundant-env.patch"
}
