# A/B env repair key spec: single source for ab/env.sh and the build-time
# check. Keys missing from the merged initial env fail repair on every boot.
# missing: fill only when absent; sync: force to the initial-env value.
# scan_dev_for_boot_part is 2017.09-only (the v5 bootstd env drops it);
# the probe greps $AB_ENV_KEYS_PROBE (merged env at build time, installed
# initial env on device) for the distro_bootcmd lineage key.

AB_ENV_MISSING_KEYS="ota_in_progress slot_retry_max slot_retry_left"
AB_ENV_SYNC_KEYS="ab_preboot ab_select_boot_part ab_select_fit_slot bootcmd"

if grep -q '^distro_bootcmd=' "${AB_ENV_KEYS_PROBE:-${AB_INITIAL_ENV}}" 2>/dev/null; then
    AB_ENV_SYNC_KEYS="${AB_ENV_SYNC_KEYS} scan_dev_for_boot_part"
fi
