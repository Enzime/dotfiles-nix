#define DT_DRV_COMPAT zmk_behavior_bluetooth_dfu

#include <zephyr/device.h>
#include <zephyr/logging/log.h>
#include <zephyr/retention/retention.h>
#include <zephyr/sys/reboot.h>

#include <drivers/behavior.h>

#include <zmk/behavior.h>

LOG_MODULE_DECLARE(zmk, CONFIG_ZMK_LOG_LEVEL);

// `DFU_MAGIC_OTA_RESET` in the Adafruit nRF52 bootloader, which starts it in
// Bluetooth DFU mode when found in `GPREGRET` instead of the USB mass storage
// mode `&bootloader` requests
#define DFU_MAGIC_OTA_RESET 0xA8

// `GPREGRET`, which upstream ZMK writes the USB mass storage magic to
static const struct device *const magic_dev = DEVICE_DT_GET(DT_CHOSEN(zmk_magic_boot_mode));

BUILD_ASSERT(DT_REG_SIZE(DT_CHOSEN(zmk_magic_boot_mode)) == 1,
             "The Adafruit bootloader reads a single byte magic from GPREGRET");

static int on_keymap_binding_pressed(struct zmk_behavior_binding *binding,
                                     struct zmk_behavior_binding_event event) {
    const uint8_t magic = DFU_MAGIC_OTA_RESET;

    int ret = retention_write(magic_dev, 0, &magic, sizeof(magic));
    if (ret < 0) {
        LOG_ERR("Failed to set the Bluetooth DFU magic (%d)", ret);
        return ZMK_BEHAVIOR_OPAQUE;
    }

    sys_reboot(SYS_REBOOT_WARM);

    return ZMK_BEHAVIOR_OPAQUE;
}

static const struct behavior_driver_api behavior_bluetooth_dfu_driver_api = {
    .binding_pressed = on_keymap_binding_pressed,
    // Reboot the half the key was pressed on, like `&bootloader`
    .locality = BEHAVIOR_LOCALITY_EVENT_SOURCE,
#if IS_ENABLED(CONFIG_ZMK_BEHAVIOR_METADATA)
    .get_parameter_metadata = zmk_behavior_get_empty_param_metadata,
#endif
};

#define BLUETOOTH_DFU_INST(n)                                                                      \
    BEHAVIOR_DT_INST_DEFINE(n, NULL, NULL, NULL, NULL, POST_KERNEL,                                \
                            CONFIG_KERNEL_INIT_PRIORITY_DEFAULT,                                   \
                            &behavior_bluetooth_dfu_driver_api);

DT_INST_FOREACH_STATUS_OKAY(BLUETOOTH_DFU_INST)
