//! What an exported PDF carries that a preview does not: the time it was made. Typst writes a creation date only when
//! the document sets one or the caller gives it a timestamp, and the archival standards (PDF/A) refuse a document that has
//! none, so an export always passes the current time, in UTC.

use std::time::{SystemTime, UNIX_EPOCH};

use typst::foundations::Datetime;
use typst_pdf::Timestamp;

/// The timestamp for `seconds` since 1970-01-01 00:00:00 UTC, or `None` for a time Typst cannot write (before year 0
/// or past what the calendar library holds).
pub fn utc_timestamp(seconds: i64) -> Option<Timestamp> {
    let (year, month, day, hour, minute, second) = civil_from_epoch(seconds);
    Datetime::from_ymd_hms(year, month, day, hour, minute, second).map(Timestamp::new_utc)
}

/// The current time, or `None` if the clock is before 1970.
pub fn now() -> Option<Timestamp> {
    let elapsed = SystemTime::now().duration_since(UNIX_EPOCH).ok()?;
    utc_timestamp(elapsed.as_secs() as i64)
}

/// A calendar date and time from seconds since the epoch (proleptic Gregorian, UTC): the days-from-civil
/// algorithm run backwards.
pub fn civil_from_epoch(seconds: i64) -> (i32, u8, u8, u8, u8, u8) {
    let days = seconds.div_euclid(86_400);
    let rest = seconds.rem_euclid(86_400);
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let day_of_era = z.rem_euclid(146_097);
    let year_of_era = (day_of_era - day_of_era / 1_460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
    let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let shifted_month = (5 * day_of_year + 2) / 153;
    let day = (day_of_year - (153 * shifted_month + 2) / 5 + 1) as u8;
    let month = if shifted_month < 10 { shifted_month + 3 } else { shifted_month - 9 } as u8;
    let year = (year_of_era + era * 400 + i64::from(month <= 2)) as i32;
    (year, month, day, (rest / 3_600) as u8, (rest % 3_600 / 60) as u8, (rest % 60) as u8)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn known_instants_have_their_dates() {
        assert_eq!(civil_from_epoch(0), (1970, 1, 1, 0, 0, 0));
        assert_eq!(civil_from_epoch(86_399), (1970, 1, 1, 23, 59, 59));
        assert_eq!(civil_from_epoch(86_400), (1970, 1, 2, 0, 0, 0));
        assert_eq!(civil_from_epoch(951_782_400), (2000, 2, 29, 0, 0, 0), "a leap day of a century divisible by 400");
        assert_eq!(civil_from_epoch(1_700_000_000), (2023, 11, 14, 22, 13, 20));
        assert_eq!(civil_from_epoch(1_709_164_800), (2024, 2, 29, 0, 0, 0));
        assert_eq!(civil_from_epoch(1_709_251_200), (2024, 3, 1, 0, 0, 0));
        assert_eq!(civil_from_epoch(4_102_444_799), (2099, 12, 31, 23, 59, 59));
        assert_eq!(civil_from_epoch(4_102_444_800), (2100, 1, 1, 0, 0, 0));
        assert_eq!(civil_from_epoch(4_107_542_400), (2100, 3, 1, 0, 0, 0), "2100 is not a leap year");
    }

    #[test]
    fn times_before_the_epoch_are_dates_too() {
        assert_eq!(civil_from_epoch(-1), (1969, 12, 31, 23, 59, 59));
        assert_eq!(civil_from_epoch(-86_400), (1969, 12, 31, 0, 0, 0));
    }

    #[test]
    fn a_timestamp_exists_for_now_and_for_ordinary_times() {
        assert!(now().is_some());
        assert!(utc_timestamp(1_700_000_000).is_some());
    }
}
