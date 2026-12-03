use super::helpers::{guest, lanes, no_prelude, scalar};
use squid_cli::project_client::ProjectClient;
use squid_cli::test_harness::{AbiValue, TempProject, squidc_bin};
use std::time::Duration;

#[test]
fn spans_preserve_lengths_lazy_reads_lifetimes_and_carries() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/fixed_scalar_spans.sq");
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", source).unwrap();
    let mut client =
        ProjectClient::open_with_timeout(squidc_bin(), entry, no_prelude(), Duration::from_secs(5))
            .unwrap();
    let mut guest = guest(&client.build().unwrap());
    assert_eq!(guest.abi().unwrap().version, 8);
    for limit in [0, 1, 2, 3, 4, 9, 33, 2, 0, 17] {
        let expected = (0..limit).filter(|turn| turn % 4 > 0).sum();
        assert_eq!(scalar(&mut guest, "varying", limit), expected);
        assert_eq!(lanes(&mut guest, "fresh", limit), [expected, expected]);
        let (mut value, mut total, mut replaced) = (10, 0, 10);
        for step in (0..limit).filter(|&step| step != 1) {
            value += 1;
            total += value;
            replaced += step;
            if step == 3 {
                break;
            }
        }
        assert_eq!(lanes(&mut guest, "carried", limit), [total, value]);
        assert_eq!(scalar(&mut guest, "replacement", limit), replaced);
    }
    for cutoff in [0, 127, 256, 512, 513] {
        assert_eq!(
            lanes(&mut guest, "filtered", cutoff),
            (cutoff + 1..=512).collect::<Vec<_>>()
        );
    }
    for index in [2, u32::MAX] {
        guest.call_expect_trap("ordered", AbiValue::U32(index));
        let trap = guest.call_expect_trap("ordered_trap", AbiValue::U32(index));
        assert!(trap.message.contains("unreachable"), "{trap:?}");
    }
    let trap = guest.call_expect_trap("ordered_trap", AbiValue::U32(0));
    assert!(trap.message.contains("divide by zero"), "{trap:?}");
    assert_eq!(lanes(&mut guest, "ordered", 0), [42, 1]);
    assert_eq!(lanes(&mut guest, "ordered", 1), [7, 1]);
}
