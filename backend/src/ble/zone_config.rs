//! The watch's workout heart rate zones: argument `0x05` of the workout group
//! in its settings service, as Gadgetbridge's `ZeppOsConfigService` reads it.

use crate::hr_zones::Zones;

pub const CONFIG_ENDPOINT: u16 = 0x000a;

const CMD_REQUEST: u8 = 0x03;
const CMD_RESPONSE: u8 = 0x04;
const CMD_SET: u8 = 0x05;
const CMD_ACK: u8 = 0x06;
const GROUP_WORKOUT: u8 = 0x09;
const GROUP_VERSION: u8 = 0x01;
const ARG_HR_ZONES: u8 = 0x05;
const TYPE_SHORT_LIST: u8 = 0x02;

/// Lowest heart rates of zones 1 to 5, then the maximum.
pub type ZoneEdges = [u16; 6];

#[derive(Debug, PartialEq, Eq)]
pub enum ConfigReply {
    Zones {
        edges: ZoneEdges,
        /// Lowest and highest value the watch accepts.
        range: (u16, u16),
    },
    /// The watch's answer to a change, with its status byte.
    Ack(u8),
}

#[must_use]
pub fn request() -> Vec<u8> {
    vec![CMD_REQUEST, 1, GROUP_WORKOUT, 1, ARG_HR_ZONES]
}

#[must_use]
pub fn set(edges: &ZoneEdges) -> Vec<u8> {
    let mut out = vec![CMD_SET, GROUP_WORKOUT, GROUP_VERSION, 0, 1];
    out.extend_from_slice(&[ARG_HR_ZONES, TYPE_SHORT_LIST, 6]);
    out.extend(edges.iter().flat_map(|edge| edge.to_le_bytes()));
    out
}

/// `None` for anything but the exact layout known to hold the zones.
#[must_use]
pub fn parse(payload: &[u8]) -> Option<ConfigReply> {
    if let [CMD_ACK, status, ..] = payload {
        return Some(ConfigReply::Ack(*status));
    }
    let header = [
        CMD_RESPONSE,
        1,
        GROUP_WORKOUT,
        GROUP_VERSION,
        1,
        1,
        ARG_HR_ZONES,
        TYPE_SHORT_LIST,
        6,
    ];
    let body: &[u8; 18] = payload.strip_prefix(&header)?.try_into().ok()?;
    let short = |i: usize| u16::from_le_bytes([body[i], body[i + 1]]);
    // Bytes 12 and 13 are the fewest and most values the list can have.
    (body[12] == 6 && body[13] == 6).then(|| ConfigReply::Zones {
        edges: std::array::from_fn(|i| short(2 * i)),
        range: (short(14), short(16)),
    })
}

/// `None` unless the user set a maximum heart rate the watch can hold.
#[must_use]
pub fn edges(zones: &Zones, range: (u16, u16)) -> Option<ZoneEdges> {
    let max_hr = zones.max_hr.filter(|_| zones.max_from_profile)?;
    let [z2, z3, z4, z5] = zones.limits;
    let z1 = (max_hr / 2).min(z2 - 1);
    let mut edges = ZoneEdges::default();
    for (edge, hr) in edges.iter_mut().zip([z1, z2, z3, z4, z5, max_hr]) {
        *edge = u16::try_from(hr).ok()?;
    }
    (edges.is_sorted_by(|a, b| a < b) && edges[0] >= range.0 && edges[5] <= range.1)
        .then_some(edges)
}

#[cfg(test)]
mod tests {
    use super::*;

    const RESPONSE: [u8; 27] = [
        4, 1, 9, 1, 1, 1, 5, 2, 6, 80, 0, 100, 0, 120, 0, 140, 0, 160, 0, 180, 0, 6, 6, 30, 0, 220,
        0,
    ];

    #[test]
    fn reads_the_watchs_zones() {
        assert_eq!(
            parse(&RESPONSE),
            Some(ConfigReply::Zones {
                edges: [80, 100, 120, 140, 160, 180],
                range: (30, 220),
            })
        );
        assert_eq!(parse(&RESPONSE[..26]), None);
        assert_eq!(parse(&[6, 1]), Some(ConfigReply::Ack(1)));
    }

    #[test]
    fn a_change_holds_the_zones_as_the_watch_lists_them() {
        let sent = set(&[80, 100, 120, 140, 160, 180]);
        assert_eq!(sent[..5], [5, 9, 1, 0, 1]);
        assert_eq!(sent[5..], RESPONSE[6..21]);
    }

    #[test]
    fn only_a_maximum_set_by_the_user_is_sent() {
        let mut zones = Zones {
            limits: [117, 137, 156, 176],
            custom: false,
            max_hr: Some(195),
            max_from_profile: true,
        };
        let sent = Some([97, 117, 137, 156, 176, 195]);
        assert_eq!(edges(&zones, (30, 220)), sent);
        assert_eq!(edges(&zones, (30, 190)), None);
        zones.max_from_profile = false;
        assert_eq!(edges(&zones, (30, 220)), None);
    }
}
