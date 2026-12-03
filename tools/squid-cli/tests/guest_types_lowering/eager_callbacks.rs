use super::helpers::run;
use squid_cli::test_harness::AbiValue::{U32, Unit};
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicU32, Ordering::Relaxed},
};

#[test]
fn boolean_operators_and_deferred_fallbacks_preserve_effect_order() {
    for owned in [false, true] {
        let storage = if owned {
            "  let marker = #[0]\n  marker[0] := 1\n"
        } else {
            ""
        };
        let source = r##"io const answer = func (host: U32 -> U32 ! {Foreign}) => return do:
__STORAGE__  use skipped_and <- false and (host 100 == 100)
  use skipped_or <- true or (host 200 == 200)
  use selected_and <- true and (host 3 == 3)
  use selected_or <- false or (host 4 == 4)
  use present <- Maybe.unwrap_or_else (func () => return host 1) ($Some 40)
  let success_value: Result [U32, Unit] = $Ok 2
  use success <- Result.unwrap_or_else (func () => return host 2) success_value
  use absent <- Maybe.unwrap_or_else (func () => return host 5) $Nothing
  use failure <- Result.unwrap_or_else (func () => return host 6) ($Err ())
  break present + success + absent + failure
"##
        .replace("__STORAGE__", storage);
        run(&source, |guest| {
            let calls = Arc::new(Mutex::new(Vec::new()));
            let log = calls.clone();
            let answer = guest
                .call_with_callback("answer", move |value| {
                    let U32(number) = value else {
                        panic!("expected U32")
                    };
                    log.lock().unwrap().push(number);
                    Ok(value)
                })
                .unwrap();
            assert_eq!(answer, U32(53), "owned={owned}");
            assert_eq!(*calls.lock().unwrap(), [3, 4, 5, 6], "owned={owned}");
        });
    }
}

#[test]
fn ordinary_callbacks_repeat_work_and_explicit_values_share_results() {
    run(
        r##"const repeat = func callback => return do:
  use first <- callback ()
  use second <- callback ()
  break first + second
const share = func callback => return do:
  use value <- callback ()
  break value + value
io const repeated = func (host: Unit -> U32 ! {Foreign}) => return repeat host
io const shared = func (host: Unit -> U32 ! {Foreign}) => return share host
"##,
        |guest| {
            let calls = Arc::new(AtomicU32::new(0));
            for (entry, expected, count) in [("repeated", 3, 2), ("shared", 6, 3)] {
                let counter = calls.clone();
                let result = guest
                    .call_with_callback(entry, move |arg| {
                        assert_eq!(arg, Unit);
                        Ok(U32(counter.fetch_add(1, Relaxed) + 1))
                    })
                    .unwrap();
                assert_eq!(result, U32(expected));
                assert_eq!(calls.load(Relaxed), count);
            }
        },
    );
}
