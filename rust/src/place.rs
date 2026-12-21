use std::fmt::Write;
use std::time::Duration;

use crate::types::{Error, Fix};

const LABEL_MAX: usize = 60; // bytes of UTF-8

/// A place that somebody shares once, for example a meeting point. It travels as an ordinary text message that is
/// nothing but a `geo:` URI (RFC 5870), so a client that knows nothing about places still shows the coordinates.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Place {
    pub latitude: f64,
    pub longitude: f64,
    /// The true position is probably within this many metres.
    pub accuracy: Option<f64>,
    /// At most 60 bytes are sent.
    pub label: String,
}

impl Place {
    /// Reads a message. None unless all of it is one valid `geo:` URI. Unknown parameters are ignored.
    pub fn parse(text: &str) -> Option<Place> {
        if text.len() > 1000 || !text.bytes().all(|b| (33..127).contains(&b)) {
            return None;
        }
        let (scheme, rest) = text.split_at_checked(4)?;
        if !scheme.eq_ignore_ascii_case("geo:") {
            return None;
        }
        let mut parts = rest.split(';');
        let numbers: Vec<f64> = parts.next()?.split(',').map(number).collect::<Option<_>>()?;
        let (&latitude, &longitude) = match &numbers[..] {
            [lat, lon] | [lat, lon, _] => (lat, lon), // a third number is the altitude
            _ => return None,
        };
        if latitude.abs() > 90.0 || longitude.abs() > 180.0 {
            return None;
        }
        let mut place = Place { latitude, longitude, ..Place::default() };
        for p in parts {
            let (key, value) = p.split_once('=').unwrap_or((p, ""));
            match key.to_ascii_lowercase().as_str() {
                "" => return None,
                "u" => place.accuracy = Some(number(value).filter(|u| *u >= 0.0)?),
                "label" => place.label = clean(&percent_decode(value).filter(|l| l.len() <= LABEL_MAX)?),
                "crs" if !value.eq_ignore_ascii_case("wgs84") => return None, // these numbers mean something else
                _ => {}
            }
        }
        Some(place)
    }

    /// The text to send: coordinates with 5 or 6 decimals, which is better than a metre.
    pub fn uri(&self) -> Result<String, Error> {
        if !(self.latitude.abs() <= 90.0 && self.longitude.abs() <= 180.0) {
            return Err(Error::Invalid); // NaN too
        }
        let mut s = format!("geo:{},{}", degrees(self.latitude), degrees(self.longitude));
        if let Some(a) = self.accuracy.filter(|a| *a >= 0.0) {
            let _ = write!(s, ";u={:.0}", a.min(1e6).ceil());
        }
        let label = clean(&self.label);
        let label = &label[..label.floor_char_boundary(LABEL_MAX)];
        if !label.is_empty() {
            s += ";label=";
            for b in label.bytes() {
                match b {
                    b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => s.push(b.into()),
                    _ => _ = write!(s, "%{b:02X}"),
                }
            }
        }
        Ok(s)
    }

    /// For measuring distance and direction.
    pub fn fix(&self) -> Fix {
        Fix { latitude: self.latitude, longitude: self.longitude, accuracy: self.accuracy.unwrap_or(0.0), age: Duration::ZERO }
    }
}

/// Digits with an optional sign and fraction. Rust's own parser also takes "nan", "+1" and "1e1".
fn number(s: &str) -> Option<f64> {
    let digits = |d: &str, max| (1..=max).contains(&d.len()) && d.bytes().all(|b| b.is_ascii_digit());
    let plain = s.strip_prefix('-').unwrap_or(s);
    let ok = match plain.split_once('.') {
        Some((whole, fraction)) => digits(whole, 15) && digits(fraction, 20),
        None => digits(plain, 15),
    };
    if ok { s.parse().ok() } else { None }
}

fn degrees(d: f64) -> String {
    let mut s = format!("{d:.6}");
    if s.ends_with('0') {
        s.pop();
    }
    if s == "-0.00000" { "0.00000".into() } else { s }
}

fn percent_decode(s: &str) -> Option<String> {
    let (mut out, mut bytes) = (Vec::new(), s.bytes());
    while let Some(b) = bytes.next() {
        let mut hex = || char::from(bytes.next()?).to_digit(16);
        out.push(if b == b'%' { (hex()? * 16 + hex()?) as u8 } else { b });
    }
    String::from_utf8(out).ok()
}

/// One line without control characters: a label is shown next to other text.
fn clean(s: &str) -> String {
    let line = |c: char| if c.is_control() || matches!(c, '\u{2028}' | '\u{2029}') { ' ' } else { c };
    s.chars().map(line).collect::<String>().trim().into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agrees_with_the_other_platforms() {
        let meeting = Place { latitude: 41.00824, longitude: 28.97836, accuracy: Some(8.0), label: "Meeting point".into() };
        let uri = "geo:41.00824,28.97836;u=8;label=Meeting%20point";
        assert_eq!((meeting.uri().unwrap().as_str(), Place::parse(uri)), (uri, Some(meeting)));

        let at = |latitude, longitude| Place { latitude, longitude, ..Place::default() };
        assert_eq!(at(-33.8567844, 151.2152967).uri().unwrap(), "geo:-33.856784,151.215297");
        assert_eq!(at(-0.0000001, 0.0).uri().unwrap(), "geo:0.00000,0.00000");
        assert_eq!(at(90.1, 0.0).uri().ok(), None);
        assert_eq!(at(f64::NAN, 0.0).uri().ok(), None);
        assert_eq!(Place::parse("geo:48.2010,16.3695,183"), Some(at(48.201, 16.3695)));
        let odd = Place { accuracy: Some(3.5), ..at(1.5, 2.0) };
        assert_eq!(Place::parse("GEO:1.5,2;CRS=WGS84;U=3.5;new=thing;flag"), Some(odd));
        assert_eq!(Place::parse("geo:1,2;label=Caf%C3%A9%20%F0%9F%9A%B2").unwrap().label, "Café 🚲");
        assert_eq!(Place::parse("geo:1,2;label=a%0Ab%07").unwrap().label, "a b");
        let long = Place { label: "é".repeat(40), ..at(1.0, 2.0) };
        assert_eq!(Place::parse(&long.uri().unwrap()).unwrap().label, "é".repeat(30));
    }

    #[test]
    fn shows_anything_else_as_text() {
        let long = format!("geo:1,2;label={}", "a".repeat(61));
        #[rustfmt::skip]
        let bad = ["geo:90.00001,0.00000", "geo:-90.1,0", "geo:0,180.00001", "geo:0,-181", "geo:", "geo:1", "geo:1,", "geo:,1",
            "geo:1,2,3,4", "geo:1e1,2", "geo:nan,2", "geo:+1,2", "geo:0x1,2", "geo:1,2 ", " geo:1,2", "geo:1,2\n", "geo:1,2 see you there",
            "Look: geo:1,2", "geo:1,2;", "geo:1,2;u=-1", "geo:1,2;u=x", "geo:1,2;label=%zz", "geo:1,2;label=%ff", "geo:1,2;label=%F0%9F",
            "geo:1,2;label=two words", "geo:1,2;label=%", "geo:1,2;crs=moon", "http://1,2", "", "geo", &long];
        for text in bad {
            assert_eq!(Place::parse(text), None, "{text}");
        }
    }
}
