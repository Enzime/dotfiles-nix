/*
 * Puts a half into Bluetooth DFU mode when the host sends a raw HID report, so
 * `glove80-flash-bt` doesn't need anyone to press `&bt_dfu`
 *
 *   byte[0..7] = "G80BTDFU"
 *   byte[8]    = target: 0xFF for this (central) half, otherwise the peripheral slot
 *   byte[9]    = CRC-8 (poly 0x07, init 0x00) over byte[0..8]
 *   byte[10..] = zero
 *
 * The magic and CRC only guard against reports meant for something else, e.g.
 * zmk-hid-viz, whose command bytes are all 0xB0 or above. Nothing is sent back
 * since zmk-raw-hid's send isn't thread-safe, the host waits for the half to
 * advertise as `AdaDFU` instead
 */

#include <string.h>

#include <zephyr/device.h>
#include <zephyr/devicetree.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/sys/atomic.h>

#include <raw_hid/events.h>

#include <zmk/behavior.h>
#include <zmk/event_manager.h>
#include <zmk/events/position_state_changed.h>

LOG_MODULE_DECLARE(zmk, CONFIG_ZMK_LOG_LEVEL);

#define BT_DFU_NODE DT_COMPAT_GET_ANY_STATUS_OKAY(zmk_behavior_bluetooth_dfu)

BUILD_ASSERT(DT_NODE_EXISTS(BT_DFU_NODE), "Needs a zmk,behavior-bluetooth-dfu node");

#define BT_DFU_DEV DEVICE_DT_NAME(BT_DFU_NODE)

#if IS_ENABLED(CONFIG_ZMK_SPLIT_BLE)
#include <zmk/split/bluetooth/service.h>
// The split link sends the behavior's name in a fixed size field
BUILD_ASSERT(sizeof(BT_DFU_DEV) <= ZMK_SPLIT_RUN_BEHAVIOR_DEV_LEN,
             "The Bluetooth DFU behavior's node name is too long to run on a peripheral");
#endif

static const uint8_t magic[] = {'G', '8', '0', 'B', 'T', 'D', 'F', 'U'};

#define TARGET_OFFSET sizeof(magic)
#define CRC_OFFSET (TARGET_OFFSET + 1)
#define PACKET_LEN (CRC_OFFSET + 1)

#define TARGET_CENTRAL 0xFF

static uint8_t crc8(const uint8_t *data, size_t len) {
    uint8_t crc = 0;
    while (len--) {
        crc ^= *data++;
        for (int i = 0; i < 8; i++) {
            crc = (crc & 0x80) ? (uint8_t)((crc << 1) ^ 0x07) : (uint8_t)(crc << 1);
        }
    }
    return crc;
}

static bool packet_valid(const uint8_t *data, uint8_t len) {
    if (len < PACKET_LEN || memcmp(data, magic, sizeof(magic)) != 0 ||
        crc8(data, CRC_OFFSET) != data[CRC_OFFSET]) {
        return false;
    }
    for (uint8_t i = PACKET_LEN; i < len; i++) {
        if (data[i] != 0) {
            return false;
        }
    }
    return true;
}

static uint8_t pending_target;
static atomic_t pending = ATOMIC_INIT(0);

// The report arrives on the USB or Bluetooth stack's thread, so the behavior
// runs from the system work queue like a key press would
static void trigger(struct k_work *work) {
    struct zmk_behavior_binding binding = {.behavior_dev = BT_DFU_DEV};
    struct zmk_behavior_binding_event event = {
        .timestamp = k_uptime_get(),
#if IS_ENABLED(CONFIG_ZMK_SPLIT)
        // `&bt_dfu` runs on the half the event came from, and this half for local
        .source = pending_target == TARGET_CENTRAL ? ZMK_POSITION_STATE_CHANGE_SOURCE_LOCAL
                                                   : pending_target,
#endif
    };

    // Doesn't return for this half
    int ret = zmk_behavior_invoke_binding(&binding, event, true);
    if (ret < 0) {
        LOG_ERR("Failed to start Bluetooth DFU on target %d (%d)", pending_target, ret);
    }
    atomic_clear(&pending);
}

static K_WORK_DELAYABLE_DEFINE(trigger_work, trigger);

// Rebooting this half straight away can beat the acknowledgement of the write
// that carried the report, which the host then sees as a failure
#define LOCAL_REBOOT_DELAY K_MSEC(100)

static int raw_hid_listener(const zmk_event_t *eh) {
    const struct raw_hid_received_event *ev = as_raw_hid_received_event(eh);
    if (ev == NULL || !packet_valid(ev->data, ev->length)) {
        return ZMK_EV_EVENT_BUBBLE;
    }

    uint8_t target = ev->data[TARGET_OFFSET];
#if IS_ENABLED(CONFIG_ZMK_SPLIT_BLE) && IS_ENABLED(CONFIG_ZMK_SPLIT_ROLE_CENTRAL)
    if (target != TARGET_CENTRAL && target >= CONFIG_ZMK_SPLIT_BLE_CENTRAL_PERIPHERALS) {
#else
    if (target != TARGET_CENTRAL) {
#endif
        LOG_WRN("Ignoring Bluetooth DFU request for unknown target %d", target);
        return ZMK_EV_EVENT_BUBBLE;
    }

    if (!atomic_cas(&pending, 0, 1)) {
        LOG_WRN("Ignoring Bluetooth DFU request while one is pending");
        return ZMK_EV_EVENT_BUBBLE;
    }

    LOG_INF("Starting Bluetooth DFU on target %d", target);
    pending_target = target;
    k_work_schedule(&trigger_work, target == TARGET_CENTRAL ? LOCAL_REBOOT_DELAY : K_NO_WAIT);

    return ZMK_EV_EVENT_BUBBLE;
}

ZMK_LISTENER(bluetooth_dfu_raw_hid, raw_hid_listener);
ZMK_SUBSCRIPTION(bluetooth_dfu_raw_hid, raw_hid_received_event);
