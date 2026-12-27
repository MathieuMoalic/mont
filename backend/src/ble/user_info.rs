//! User-info message (chunked endpoint `0x0017`), in Gadgetbridge's
//! `ZeppOsUserInfoService` format.

use chrono::{Datelike, NaiveDate};

use crate::profile::Profile;

const ALIAS: &str = "mont";
/// Java `String.hashCode()` of [`ALIAS`].
const USER_ID: u64 = 3_357_416;
const REGION: &str = "FR";

/// Encode the message. The watch refuses data fetches after a reboot until it
/// has received one, so unset fields get a default.
#[must_use]
#[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)] // calendar values fit, the weight is clamped
pub fn encode(profile: &Profile) -> Vec<u8> {
    let birth = profile
        .birth_date
        .as_deref()
        .and_then(|d| d.parse().ok())
        .or_else(|| NaiveDate::from_ymd_opt(1990, 6, 1))
        .unwrap_or_default();
    let sex = match profile.sex.as_deref() {
        Some("male") => 0,
        Some("other") => 2,
        _ => 1,
    };
    let height = u16::try_from(profile.height_cm.unwrap_or(176)).unwrap_or(176);
    let weight = (profile.weight_kg.unwrap_or(50.0) * 200.0)
        .round()
        .clamp(0.0, f64::from(u16::MAX)) as u16;

    let mut out = vec![0x01, 0x4f, 0x07, 0x00, 0x00];
    out.extend_from_slice(&(birth.year() as u16).to_le_bytes());
    out.extend_from_slice(&[birth.month() as u8, birth.day() as u8, sex]);
    out.extend_from_slice(&height.to_le_bytes());
    out.extend_from_slice(&weight.to_le_bytes());
    out.extend_from_slice(&USER_ID.to_le_bytes());
    out.extend_from_slice(REGION.as_bytes());
    out.extend_from_slice(&[0x00, 0x09]);
    out.extend_from_slice(ALIAS.as_bytes());
    out.push(0x00);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_the_profile() {
        let profile = Profile {
            birth_date: Some("1985-12-31".into()),
            height_cm: Some(183),
            sex: Some("male".into()),
            weight_kg: Some(72.4),
            ..Profile::default()
        };
        let bytes = encode(&profile);
        assert_eq!(&bytes[5..7], &1985u16.to_le_bytes());
        assert_eq!(&bytes[7..10], &[12, 31, 0]);
        assert_eq!(&bytes[10..12], &183u16.to_le_bytes());
        assert_eq!(&bytes[12..14], &14_480u16.to_le_bytes());
        assert_eq!(&bytes[22..], b"FR\0\x09mont\0");
    }

    #[test]
    fn an_empty_profile_keeps_the_defaults() {
        assert_eq!(
            encode(&Profile::default())[5..14],
            [0xc6, 0x07, 6, 1, 1, 176, 0, 0x10, 0x27]
        );
    }

    #[test]
    fn user_id_is_the_alias_hash() {
        let hash = ALIAS
            .bytes()
            .fold(0i32, |h, b| h.wrapping_mul(31).wrapping_add(i32::from(b)));
        assert_eq!(USER_ID, u64::from(hash.unsigned_abs()));
    }
}
