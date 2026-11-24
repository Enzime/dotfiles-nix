//! Reading a monitor's input source over DDC/CI.
//!
//! The monitor is read with raw DDC/CI through the I2C_RDWR ioctl instead
//! of ddcutil, as ddcutil consults the connector's sysfs status and EDID
//! and refuses to talk to a connector that reports disconnected, which is
//! exactly the state we put it in.

use std::fs::{File, OpenOptions};
use std::io;
use std::os::fd::AsRawFd;
use std::thread;
use std::time::Duration;

/// Reads the input source (VCP 0x60) of the monitor on an I2C bus.
pub trait Ddc {
    /// `None` when the monitor didn't answer with a valid reply.
    fn read_input(&mut self, bus: u32) -> Option<u8>;
}

/// The real monitors, through `/dev/i2c-N`.
pub struct I2c;

/// The DDC/CI I2C address.
const ADDRESS: u16 = 0x37;
/// DDC/CI Get VCP Feature 0x60 request, 0xdc is its checksum.
const REQUEST: [u8; 5] = [0x51, 0x82, 0x01, 0x60, 0xdc];
/// DDC/CI wants at least 40 ms before the reply is read.
const REPLY_DELAY: Duration = Duration::from_millis(50);

// From <linux/i2c-dev.h> and <linux/i2c.h>
const I2C_RDWR: libc::c_ulong = 0x0707;
const I2C_M_RD: u16 = 0x0001;

#[repr(C)]
struct I2cMsg {
    addr: u16,
    flags: u16,
    len: u16,
    buf: *mut u8,
}

#[repr(C)]
struct I2cRdwrIoctlData {
    msgs: *mut I2cMsg,
    nmsgs: u32,
}

/// Transfers a single message, returning how many messages went through.
fn transfer(file: &File, flags: u16, buf: &mut [u8]) -> io::Result<libc::c_int> {
    let mut msg = I2cMsg {
        addr: ADDRESS,
        flags,
        len: u16::try_from(buf.len()).map_err(|_| io::ErrorKind::InvalidInput)?,
        buf: buf.as_mut_ptr(),
    };
    let mut data = I2cRdwrIoctlData {
        msgs: &mut msg,
        nmsgs: 1,
    };
    // SAFETY: data points to one message whose buffer is valid for len
    // bytes, and both outlive the call.
    let sent = unsafe { libc::ioctl(file.as_raw_fd(), I2C_RDWR as _, &mut data) };
    if sent < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(sent)
    }
}

impl Ddc for I2c {
    fn read_input(&mut self, bus: u32) -> Option<u8> {
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .open(format!("/dev/i2c-{bus}"))
            .ok()?;
        transfer(&file, 0, &mut REQUEST.clone()).ok()?;
        thread::sleep(REPLY_DELAY);
        let mut reply = [0; 11];
        if transfer(&file, I2C_M_RD, &mut reply).ok()? < 1 {
            return None;
        }
        parse_reply(&reply)
    }
}

/// Extracts the current value from a Get VCP Feature 0x60 reply:
/// 0x6e 0x88 0x02 <result> 0x60 <type> <max hi> <max lo> <cur hi> <cur lo> <checksum>
pub fn parse_reply(reply: &[u8; 11]) -> Option<u8> {
    let checksum = reply[..10].iter().fold(0x50, |sum, byte| sum ^ byte);
    if reply[1] != 0x88 || reply[3] != 0 || reply[4] != 0x60 || reply[10] != checksum {
        return None;
    }
    // The S2721DGF puts junk in the high byte (0x0f11 for HDMI-1)
    Some(reply[9])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn reply(result: u8, current: [u8; 2]) -> [u8; 11] {
        let mut reply = [
            0x6e, 0x88, 0x02, result, 0x60, 0x00, 0x00, 0x12, current[0], current[1], 0,
        ];
        reply[10] = reply[..10].iter().fold(0x50, |sum, byte| sum ^ byte);
        reply
    }

    #[test]
    fn valid_reply() {
        assert_eq!(parse_reply(&reply(0, [0x00, 0x0f])), Some(0x0f));
    }

    #[test]
    fn high_byte_is_ignored() {
        assert_eq!(parse_reply(&reply(0, [0x0f, 0x11])), Some(0x11));
    }

    #[test]
    fn unsupported_feature_is_rejected() {
        assert_eq!(parse_reply(&reply(1, [0x00, 0x0f])), None);
    }

    #[test]
    fn bad_checksum_is_rejected() {
        let mut bad = reply(0, [0x00, 0x0f]);
        bad[10] ^= 1;
        assert_eq!(parse_reply(&bad), None);
    }

    #[test]
    fn other_feature_is_rejected() {
        let mut other = reply(0, [0x00, 0x0f]);
        other[4] = 0x10;
        other[10] ^= 0x60 ^ 0x10;
        assert_eq!(parse_reply(&other), None);
    }

    #[test]
    fn junk_is_rejected() {
        assert_eq!(parse_reply(&[0xff; 11]), None);
        assert_eq!(parse_reply(&[0; 11]), None);
    }
}
