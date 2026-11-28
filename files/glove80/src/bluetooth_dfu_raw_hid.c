/*
 * Lets `glove80-flash-bt` put a half into Bluetooth DFU mode without anyone
 * pressing `&bt_dfu`, and tell which half is in it, over raw HID reports:
 *
 *   byte[0..7] = "G80BTDFU" to put a half into Bluetooth DFU mode, or
 *                "G80ADDRS" to ask for the halves' Bluetooth addresses
 *   byte[8]    = "G80BTDFU": target, 0xFF for this (central) half, otherwise the
 *                peripheral slot. "G80ADDRS": zero
 *   byte[9]    = CRC-8 (poly 0x07, init 0x00) over byte[0..8]
 *   byte[10..] = zero
 *
 * "G80ADDRS" is answered with
 *
 *   byte[0..7]  = "G80ADDRS"
 *   byte[8]     = number of halves that follow
 *   byte[9..]   = per half, its target as above then its address, most
 *                 significant byte first
 *
 * The magics and CRC only guard against reports meant for something else, e.g.
 * zmk-hid-viz, whose command bytes are all 0xB0 or above. zmk-raw-hid's send
 * isn't thread-safe, so a module also sending reports (zmk-hid-viz does) could
 * garble the answer, which the host would then ignore
 */

#include <string.h>

#include <zephyr/bluetooth/bluetooth.h>
#include <zephyr/bluetooth/conn.h>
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

static const uint8_t dfu_magic[] = {'G', '8', '0', 'B', 'T', 'D', 'F', 'U'};
static const uint8_t addresses_magic[] = {'G', '8', '0', 'A', 'D', 'D', 'R', 'S'};

BUILD_ASSERT(sizeof(dfu_magic) == sizeof(addresses_magic));

#define ARG_OFFSET sizeof(dfu_magic)
#define CRC_OFFSET (ARG_OFFSET + 1)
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

static bool packet_valid(const uint8_t *data, uint8_t len, const uint8_t *magic) {
    if (len < PACKET_LEN || memcmp(data, magic, sizeof(dfu_magic)) != 0 ||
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

static void request_dfu(uint8_t target) {
#if IS_ENABLED(CONFIG_ZMK_SPLIT_BLE) && IS_ENABLED(CONFIG_ZMK_SPLIT_ROLE_CENTRAL)
    if (target != TARGET_CENTRAL && target >= CONFIG_ZMK_SPLIT_BLE_CENTRAL_PERIPHERALS) {
#else
    if (target != TARGET_CENTRAL) {
#endif
        LOG_WRN("Ignoring Bluetooth DFU request for unknown target %d", target);
        return;
    }

    if (!atomic_cas(&pending, 0, 1)) {
        LOG_WRN("Ignoring Bluetooth DFU request while one is pending");
        return;
    }

    LOG_INF("Starting Bluetooth DFU on target %d", target);
    pending_target = target;
    k_work_schedule(&trigger_work, target == TARGET_CENTRAL ? LOCAL_REBOOT_DELAY : K_NO_WAIT);
}

#define COUNT_OFFSET sizeof(addresses_magic)

static uint8_t reply[CONFIG_RAW_HID_REPORT_SIZE];

BUILD_ASSERT(sizeof(reply) >= COUNT_OFFSET + 1 + 2 * (1 + sizeof(((bt_addr_t *)0)->val)),
             "Raw HID reports are too small for both halves' addresses");

struct reply_state {
    size_t len;
    uint8_t next_slot;
};

static void append_address(struct reply_state *state, uint8_t target, const bt_addr_le_t *addr) {
    if (state->len + 1 + sizeof(addr->a.val) > sizeof(reply)) {
        return;
    }
    reply[state->len++] = target;
    for (int i = sizeof(addr->a.val) - 1; i >= 0; i--) {
        reply[state->len++] = addr->a.val[i];
    }
    reply[COUNT_OFFSET]++;
}

// Like ZMK's split central, the connections this half is central for are to
// its peripherals. Numbered in connection order, which only matters with more
// than one peripheral
static void append_peripheral(struct bt_conn *conn, void *data) {
    struct bt_conn_info info;
    if (bt_conn_get_info(conn, &info) < 0 || info.role != BT_CONN_ROLE_CENTRAL) {
        return;
    }
    struct reply_state *state = data;
    append_address(state, state->next_slot++, info.le.dst);
}

static void report_addresses(struct k_work *work) {
    memset(reply, 0, sizeof(reply));
    memcpy(reply, addresses_magic, sizeof(addresses_magic));
    struct reply_state state = {.len = COUNT_OFFSET + 1};

    bt_addr_le_t own[CONFIG_BT_ID_MAX];
    size_t count = ARRAY_SIZE(own);
    bt_id_get(own, &count);
    if (count > BT_ID_DEFAULT) {
        append_address(&state, TARGET_CENTRAL, &own[BT_ID_DEFAULT]);
    }
    bt_conn_foreach(BT_CONN_TYPE_LE, append_peripheral, &state);

    raise_raw_hid_sent_event((struct raw_hid_sent_event){.data = reply, .length = sizeof(reply)});
}

static K_WORK_DEFINE(report_work, report_addresses);

static int raw_hid_listener(const zmk_event_t *eh) {
    const struct raw_hid_received_event *ev = as_raw_hid_received_event(eh);
    if (ev == NULL) {
        return ZMK_EV_EVENT_BUBBLE;
    }

    if (packet_valid(ev->data, ev->length, dfu_magic)) {
        request_dfu(ev->data[ARG_OFFSET]);
    } else if (packet_valid(ev->data, ev->length, addresses_magic) && ev->data[ARG_OFFSET] == 0) {
        k_work_submit(&report_work);
    }

    return ZMK_EV_EVENT_BUBBLE;
}

ZMK_LISTENER(bluetooth_dfu_raw_hid, raw_hid_listener);
ZMK_SUBSCRIPTION(bluetooth_dfu_raw_hid, raw_hid_received_event);
