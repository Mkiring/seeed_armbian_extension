# Seeed reComputer RK35xx: U-Boot SPL loader post-processing hooks.
# Maskrom-recovery support, invoked from
# rockchip64_common.inc::uboot_custom_postprocess(); without the
# extension that file falls back to upstream mkimage-only behavior.
#   - boot_merger spl_loader for RK3576/RK3588; spl_loader_maskrom.bin
#     ships in the u-boot deb for every board (gate-free target_files)
#   - RK3588 idbloader.img via mkimage (its INI lacks CREATE_IDB)
#   - usbplug: rkbin blob by default; RK_COMPILE_USBPLUG=yes recompiles
#     from patched U-Boot source (new SPI flash vendor support)

# Run before Armbian creates the main U-Boot .config. This lets the ordinary
# framework build remain the sole producer of SPL, BL33, u-boot.itb and tools.
function pre_config_uboot_target__010_seeed_prebuild_usbplug() {
	[[ "${RK_COMPILE_USBPLUG:-no}" == "yes" ]] || return 0

	case "${BOOT_SOC:-}" in
		rk3576|rk3588)
			_seeed_compile_usbplug "${BOOT_SOC}"
			;;
		*)
			return 0
			;;
	esac

	# USBPlug shares the U-Boot source tree; mrproper (not clean) is
	# needed before Armbian configures main U-Boot below.
	run_host_command_logged CCACHE_BASEDIR="$(pwd)" pipetty make mrproper
	display_alert "USBPlug build tree cleaned" "Armbian will now configure and build main U-Boot" "info"
}

# Compile usbplug from patched U-Boot source for new SPI flash vendor
# support. Args: $1 = SoC ("rk3576"/"rk3588"). ARCH=arm always (usbplug
# is 32-bit). USBPLUG_BUILT_PATH holds a copy outside the source tree
# (command-substitution hygiene; mrproper-proof).
_seeed_compile_usbplug() {
	local soc="$1"
	local usbplug_dir
	display_alert "Compiling usbplug from source" "${soc} Maskrom recovery" "info"

	# v5 tree ships single-stage <board>-usbplug defconfig (SPI NOR
	# recovery configs folded in); 2017.09 uses two-stage
	# rockchip-usbplug_defconfig + configs/<soc>-usbplug.config overlay.
	if [[ -f "configs/recomputer-${soc}-devkit-usbplug_defconfig" ]]; then
		run_host_command_logged CCACHE_BASEDIR="$(pwd)" \
			pipetty make "recomputer-${soc}-devkit-usbplug_defconfig" "${cross_compile}" "ARCH=arm"
	else
		run_host_command_logged CCACHE_BASEDIR="$(pwd)" \
			pipetty make "rockchip-usbplug_defconfig" "${cross_compile}" "ARCH=arm"
		run_host_command_logged scripts/kconfig/merge_config.sh -m .config "configs/${soc}-usbplug.config"
	fi

	# RK3588 usbplug config disables SPI flash support, but Maskrom SPI
	# NOR recovery needs it; RK3576 has it enabled. 2017.09 two-stage only.
	if [[ "$soc" == "rk3588" && ! -f "configs/recomputer-${soc}-devkit-usbplug_defconfig" ]]; then
		sed -i 's/# CONFIG_ROCKCHIP_SFC is not set/CONFIG_ROCKCHIP_SFC=y/' .config
		sed -i 's/# CONFIG_MTD is not set/CONFIG_MTD=y/' .config
		sed -i 's/# CONFIG_MTD_BLK is not set/CONFIG_MTD_BLK=y/' .config
		sed -i 's/# CONFIG_MTD_DEVICE is not set/CONFIG_MTD_DEVICE=y/' .config
		sed -i 's/# CONFIG_SPI_FLASH is not set/CONFIG_SPI_FLASH=y/' .config
	fi

	run_host_command_logged CCACHE_BASEDIR="$(pwd)" \
		pipetty make "olddefconfig" "${cross_compile}" "ARCH=arm"
	sed -i 's/-Werror//g' Makefile scripts/Makefile.build

	run_host_command_logged CCACHE_BASEDIR="$(pwd)" \
		pipetty make "${CTHREADS}" "${cross_compile}" "ARCH=arm"

	# mrproper below wipes every USBPlug build product; keep the
	# artifact outside the shared tree.
	usbplug_dir="${WORKDIR}/usbplug"
	mkdir -p "${usbplug_dir}" || exit_with_error "Cannot create USBPlug artifact directory" "${usbplug_dir}"
	USBPLUG_BUILT_PATH="${usbplug_dir}/usbplug-${soc}.bin"
	install -m 0644 usbplug.bin "${USBPLUG_BUILT_PATH}" ||
		exit_with_error "Failed to preserve compiled USBPlug" "${USBPLUG_BUILT_PATH}"
	display_alert "usbplug compiled" "$(du -h ${USBPLUG_BUILT_PATH} | cut -f1)" "info"
}

# Hook invoked from uboot_custom_postprocess() spl-blobs case.
# Args: $1 = BOOT_SOC, $2 = SPL_BIN_PATH (DDR blob), $3 = FLASH_BOOT_BIN (mainline
# ./spl/u-boot-spl.bin or vendor VENDOR_SPL_PATH for vendor-spl-blobs scenario).
board_uboot_spl_blobs_postprocess() {
	local boot_soc="$1"
	local spl_bin_path="$2"
	local flash_boot_bin="$3"

	case "$boot_soc" in
		rk3576)
			_seeed_rk3576_spl_loader "$spl_bin_path" "$flash_boot_bin"
			;;
		rk3588)
			_seeed_rk3588_spl_loader "$spl_bin_path" "$flash_boot_bin"
			;;
		*)
			# Fallback to upstream mkimage path for any other SoC (defensive; the
			# extension is only enabled for Seeed rk3576/rk3588 boards in practice).
			display_alert "mkimage for '${boot_soc}' (Seeed hook fallback)" "SPL_BIN_PATH: ${spl_bin_path}" "debug"
			run_host_command_logged tools/mkimage -n "${BOOT_SOC_MKIMAGE}" -T rksd \
				-d "${spl_bin_path}:spl/u-boot-spl.bin" idbloader.img
			;;
	esac
}

# --- RK3576: boot_merger from RK3576MINIALL.ini + optional prebuilt usbplug ---
_seeed_rk3576_spl_loader() {
	local spl_bin_path="$1"
	local flash_boot_bin="$2"

	display_alert "boot_merger for 'rk3576' for scenario ${BOOT_SCENARIO}" \
		"SPL_BIN_PATH: ${spl_bin_path}" "debug"

	# vendor-next: RKBOOT/RK3576MINIALL_V5.ini yields idbloader +
	# maskrom loader in one run; the 2017.09 flow below is BRANCH=vendor.
	if [[ "${BRANCH:-}" == "vendor-next" ]]; then
		local usbplug_v5="${RKBIN_DIR}/bin/rk35/rk3576_usbplug_v1.04.bin"
		if [[ "${RK_COMPILE_USBPLUG:-no}" == "yes" ]]; then
			[[ -f "${USBPLUG_BUILT_PATH:-}" ]] ||
				exit_with_error "Prebuilt RK3576 USBPlug artifact is missing" "${USBPLUG_BUILT_PATH:-<unset>}"
			usbplug_v5="${USBPLUG_BUILT_PATH}"
		fi
		local rkboot_ini_v5=rk3576-v5.ini
		cp $RKBIN_DIR/RKBOOT/RK3576MINIALL_V5.ini $rkboot_ini_v5
		sed -i -e "s|FlashBoost=.*$|FlashBoost=${RKBIN_DIR}/bin/rk35/rk3576_boost_v1.03.bin|" \
		       -e "s|FlashData=.*$|FlashData=${spl_bin_path}|" \
		       -e "s|FlashBoot=.*$|FlashBoot=${flash_boot_bin}|" \
		       -e "s|Path1=.*rk3576_ddr.*$|Path1=${spl_bin_path}|" \
		       -e "s|Path1=.*rk3576_usbplug.*$|Path1=${usbplug_v5}|" \
		       -e "s|^PATH=.*$|PATH=spl_loader_maskrom.bin|" \
		       -e "s|^IDB_PATH=.*$|IDB_PATH=idbloader.img|" $rkboot_ini_v5
		run_host_x86_binary_logged $RKBIN_DIR/tools/boot_merger $rkboot_ini_v5
		rm -f $rkboot_ini_v5
		display_alert "maskrom spl_loader (v5) ready for deb packaging" \
			"$(du -h spl_loader_maskrom.bin | cut -f1)" "info"
		return 0
	fi

	local rkboot_ini=rk3576.ini
	cp $RKBIN_DIR/rk35/RK3576MINIALL.ini $rkboot_ini
	sed -i "s|FlashBoost=.*$|FlashBoost=${RKBIN_DIR}/rk35/rk3576_boost_v1.02.bin|g" $rkboot_ini
	sed -i "s|Path1=.*rk3576_ddr.*$|Path1=${spl_bin_path}|g" $rkboot_ini

	# Default: rkbin usbplug blob; source-built artifact (built before
	# main U-Boot config, so this step never touches the build tree).
	local usbplug_path="${RKBIN_DIR}/rk35/rk3576_usbplug_v1.03.bin"
	if [[ "${RK_COMPILE_USBPLUG:-no}" == "yes" ]]; then
		[[ -f "${USBPLUG_BUILT_PATH:-}" ]] ||
			exit_with_error "Prebuilt RK3576 USBPlug artifact is missing" "${USBPLUG_BUILT_PATH:-<unset>}"
		usbplug_path="${USBPLUG_BUILT_PATH}"
	fi
	sed -i "s|Path1=.*rk3576_usbplug.*$|Path1=${usbplug_path}|g" $rkboot_ini

	sed -i "s|FlashData=.*$|FlashData=${spl_bin_path}|g" $rkboot_ini
	sed -i "s|FlashBoot=.*$|FlashBoot=${flash_boot_bin}|g" $rkboot_ini
	sed -i "s|IDB_PATH=.*$|IDB_PATH=idbloader.img|g" $rkboot_ini
	run_host_x86_binary_logged $RKBIN_DIR/tools/boot_merger $rkboot_ini
	rm -f $rkboot_ini

	# Ship spl_loader_maskrom.bin for every board: the SPI-gated
	# packaging hook silently dropped it on non-BOOT_SUPPORT_SPI boards
	# (industrial / module-devkit); target_files here is gate-free.
	cp rk3576_spl_loader_*.bin spl_loader_maskrom.bin 2>/dev/null && {
		display_alert "maskrom spl_loader ready for deb packaging" \
			"$(du -h spl_loader_maskrom.bin | cut -f1)" "info"
		target_files+=" spl_loader_maskrom.bin"
		display_alert "maskrom spl_loader added to u-boot deb" \
			"$(du -h spl_loader_maskrom.bin | cut -f1)" "info"
	}
}

# --- RK3588: inline INI (rkbin-tools has no RK3588MINIALL.ini) + boot_merger ---
_seeed_rk3588_spl_loader() {
	local spl_bin_path="$1"
	local flash_boot_bin="$2"

	display_alert "boot_merger for 'rk3588' for scenario ${BOOT_SCENARIO}" \
		"SPL_BIN_PATH: ${spl_bin_path}" "debug"
	local rkboot_ini=rk3588.ini
	# RK3588 MINIALL INI not in rkbin-tools; create inline (no FlashBoost, 2 loader parts)
	cat > $rkboot_ini << 'RK3588EOF'
[CHIP_NAME]
NAME=RK3588
[VERSION]
MAJOR=1
MINOR=11
[CODE471_OPTION]
NUM=1
Path1=__DDR_PATH__
Sleep=1
[CODE472_OPTION]
NUM=1
Path1=__USBPLUG_PATH__
[LOADER_OPTION]
NUM=2
LOADER1=FlashData
LOADER2=FlashBoot
FlashData=__DDR_PATH__
FlashBoot=__SPL_PATH__
[OUTPUT]
PATH=rk3588_spl_loader.bin
[SYSTEM]
NEWIDB=true
[FLAG]
471_RC4_OFF=true
RC4_OFF=true
[BOOT1_PARAM]
WORD_0=0x0
WORD_1=0x0
WORD_2=0x0
WORD_3=0x0
WORD_4=0x0
WORD_5=0x0
WORD_6=0x0
WORD_7=0x0
RK3588EOF
	sed -i "s|__DDR_PATH__|${spl_bin_path}|g" $rkboot_ini
	sed -i "s|__SPL_PATH__|${flash_boot_bin}|g" $rkboot_ini

	# vendor-next RKBIN_DIR has bin/rk35/ prefix; vendor uses rk35/.
	# RK_COMPILE_USBPLUG=yes swaps in the source-built artifact (built
	# before main U-Boot config, so this step never touches the tree).
	local usbplug_path="${RKBIN_DIR}/rk35/rk3588_usbplug_v1.11.bin"
	[[ "${BRANCH:-}" == "vendor-next" ]] && usbplug_path="${RKBIN_DIR}/bin/rk35/rk3588_usbplug_v1.11.bin"
	if [[ "${RK_COMPILE_USBPLUG:-no}" == "yes" ]]; then
		[[ -f "${USBPLUG_BUILT_PATH:-}" ]] ||
			exit_with_error "Prebuilt RK3588 USBPlug artifact is missing" "${USBPLUG_BUILT_PATH:-<unset>}"
		usbplug_path="${USBPLUG_BUILT_PATH}"
	fi
	sed -i "s|__USBPLUG_PATH__|${usbplug_path}|g" $rkboot_ini

	run_host_x86_binary_logged $RKBIN_DIR/tools/boot_merger $rkboot_ini
	rm -f $rkboot_ini
	# boot_merger creates spl_loader but not idbloader.img; mkimage
	# instead (RK3588 INI lacks CREATE_IDB; adding it corrupts spl_loader)
	run_host_command_logged tools/mkimage -n "${BOOT_SOC_MKIMAGE}" -T rksd \
		-d "${spl_bin_path}:spl/u-boot-spl.bin" idbloader.img

	# Same gate-free ship as the RK3576 path above.
	cp rk3588_spl_loader*.bin spl_loader_maskrom.bin 2>/dev/null && {
		display_alert "maskrom spl_loader ready for deb packaging" \
			"$(du -h spl_loader_maskrom.bin | cut -f1)" "info"
		target_files+=" spl_loader_maskrom.bin"
		display_alert "maskrom spl_loader added to u-boot deb" \
			"$(du -h spl_loader_maskrom.bin | cut -f1)" "info"
	}
}

# SPI hook backstop: shipping moved to the spl-blobs hooks (gate-free);
# only catches paths that produced spl_loader_maskrom.bin outside them.
board_uboot_spi_image_after_build() {
	[[ " ${target_files} " != *" spl_loader_maskrom.bin "* ]] || return 0
	if [[ -f spl_loader_maskrom.bin ]]; then
		target_files+=" spl_loader_maskrom.bin"
		display_alert "maskrom spl_loader added to u-boot deb" \
			"$(du -h spl_loader_maskrom.bin | cut -f1)" "info"
	fi
}

# Export the image's u-boot deb loaders to ${DEST}/images/<BOARD>/loaders/
# <plain|secure>/ as .xz + .sha256: spl_loader_maskrom.bin (every board),
# rkspi_loader.img (only layouts that build one). plain and secure never
# share a directory; secure legs rebuild both files signed.
function pre_umount_final_image__902_export_production_loaders() {
	local uboot_dir="" candidate f sec out_dir exported=""
	for candidate in "${MOUNT}"/usr/lib/linux-u-boot-*; do
		[[ -d "${candidate}" ]] && uboot_dir="${candidate}"
	done
	if [[ -z "${uboot_dir}" ]]; then
		display_alert "Production loaders" \
			"no linux-u-boot-* payload dir in the image — nothing to export" "warn"
		return 0
	fi

	# OP-TEE secure-rootfs has an unsigned bootchain; only the full
	# signed profile belongs in loaders/secure.
	if rk_full_secure_boot_enabled; then
		sec="secure"
	else
		sec="plain"
	fi

	out_dir="${DEST}/images/${BOARD}/loaders/${sec}"
	mkdir -p "${out_dir}"

	for f in spl_loader_maskrom.bin rkspi_loader.img; do
		[[ -f "${uboot_dir}/${f}" ]] || continue
		xz -T0 -c "${uboot_dir}/${f}" > "${out_dir}/${f}.xz" ||
			exit_with_error "Production loaders" "failed to compress ${uboot_dir}/${f}"
		(
			cd "${out_dir}" && sha256sum "${f}.xz" > "${f}.xz.sha256"
		) || exit_with_error "Production loaders" "failed to checksum ${out_dir}/${f}.xz"
		exported+=" ${f}.xz"
	done

	if [[ -z "${exported}" ]]; then
		display_alert "Production loaders" \
			"neither loader found in the u-boot deb — nothing exported" "warn"
		return 0
	fi
	display_alert "Production loaders" \
		"exported${exported} -> images/${BOARD}/loaders/${sec}" "info"
	return 0
}
