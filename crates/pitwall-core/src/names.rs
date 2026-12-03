//! 새 worktree 브랜치 자동 이름 (DESIGN.md 4.6 "브랜치 이름 자동").
//! 서킷 이름 목록에서 쓰이지 않는 것을 고른다. 다 쓰면 `-2`, `-3`…을 붙인다.

/// 서킷 이름. 소문자 영문 한 단어라 `git check-ref-format --branch`를 늘 통과한다.
pub const CIRCUITS: &[&str] = &[
    "monza",
    "suzuka",
    "spa",
    "imola",
    "interlagos",
    "silverstone",
    "zandvoort",
    "baku",
    "monaco",
    "hockenheim",
    "nurburgring",
    "hungaroring",
    "catalunya",
    "jerez",
    "estoril",
    "portimao",
    "mugello",
    "magnycours",
    "paulricard",
    "kyalami",
    "sepang",
    "shanghai",
    "fuji",
    "okayama",
    "yeongam",
    "sakhir",
    "jeddah",
    "losail",
    "yas",
    "marinabay",
    "albertpark",
    "adelaide",
    "bathurst",
    "phillipisland",
    "montreal",
    "austin",
    "lasvegas",
    "miami",
    "watkinsglen",
    "indianapolis",
    "sebring",
    "daytona",
    "lagunaseca",
    "longbeach",
    "roadamerica",
    "mosport",
    "mexico",
    "jacarepagua",
    "buenosaires",
    "termas",
    "spielberg",
    "zeltweg",
    "brno",
    "assen",
    "brandshatch",
    "donington",
    "aintree",
    "goodwood",
    "snetterton",
    "lemans",
    "dijon",
    "reims",
    "rouen",
    "clermont",
    "nivelles",
    "zolder",
    "anderstorp",
    "avus",
    "pescara",
    "monsanto",
    "boavista",
    "montjuic",
    "jarama",
    "valencia",
    "aragon",
    "misano",
    "vallelunga",
    "sochi",
    "istanbul",
    "mandalika",
    "buriram",
    "motegi",
    "sugo",
    "tsukuba",
    "macau",
    "zhuhai",
    "inje",
    "riverside",
    "sonoma",
    "barber",
    "pocono",
    "oschersleben",
    "sachsenring",
    "lausitz",
    "kymiring",
    "hidalgo",
    "sentul",
    "cadwell",
    "oulton",
    "knockhill",
];

/// `taken`이 참인 이름은 건너뛰고 하나를 고른다. `seed`로 시작 위치를 정한다(무작위는 부르는 쪽).
/// 숫자 없는 이름을 다 쓰면 `-2`, 그것도 다 쓰면 `-3`…처럼 가장 작은 숫자부터 쓴다.
pub fn pick(seed: u64, taken: impl Fn(&str) -> bool) -> String {
    let names = CIRCUITS;
    let n = names.len();
    let start = (seed % n as u64) as usize;
    for tier in 1u64.. {
        for i in 0..n {
            let base = names[(start + i) % n];
            let name = if tier == 1 {
                base.to_owned()
            } else {
                format!("{base}-{tier}")
            };
            if !taken(&name) {
                return name;
            }
        }
    }
    unreachable!("tier는 끝없이 늘어난다")
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn names_are_lowercase_single_words() {
        for n in CIRCUITS {
            assert!(
                !n.is_empty() && n.chars().all(|c| c.is_ascii_lowercase()),
                "{n}"
            );
        }
        let set: HashSet<_> = CIRCUITS.iter().collect();
        assert_eq!(set.len(), CIRCUITS.len(), "겹치는 이름");
        assert!(CIRCUITS.len() >= 100, "{}", CIRCUITS.len());
    }

    #[test]
    fn picks_from_the_list_starting_at_seed() {
        let names = CIRCUITS;
        assert_eq!(pick(0, |_| false), names[0]);
        assert_eq!(pick(3, |_| false), names[3]);
        assert_eq!(pick(names.len() as u64 + 1, |_| false), names[1]);
    }

    #[test]
    fn skips_taken_names() {
        let names = CIRCUITS;
        let taken: HashSet<&str> = [names[5], names[6]].into();
        assert_eq!(pick(5, |n| taken.contains(n)), names[7]);
    }

    #[test]
    fn adds_numbers_when_every_name_is_taken() {
        let names = CIRCUITS;
        let mut taken: HashSet<String> = names.iter().map(|s| s.to_string()).collect();
        assert_eq!(pick(2, |n| taken.contains(n)), format!("{}-2", names[2]));
        for n in names {
            taken.insert(format!("{n}-2"));
        }
        assert_eq!(pick(0, |n| taken.contains(n)), format!("{}-3", names[0]));
    }

    #[test]
    fn picked_names_never_repeat() {
        let mut taken = HashSet::new();
        for i in 0..250u64 {
            let n = pick(i * 7, |n| taken.contains(n));
            assert!(taken.insert(n));
        }
    }
}
