use std::sync::{Arc, Mutex};

use super::helpers::{as_words, memory_bytes, words};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{
    AbiValue,
    AbiValue::{Bool, F32, U32, Unit},
    GuestInstance, TempProject, compile_source,
};

const MAIN: &str = r###"
import * as text from "std/text"
import * as words from "./words"
io const answer = func () => return text.concat (words.words true) (text.format false)
"###;
const SOURCE: &str = r###"
import * as text from "std/text"
type Ticket is data = $Ticket U32
impl TicketFormat : text.Format Ticket = {
  const format = func ($Ticket number) => return text.concat "ticket " (text.from_u32 number),
}
io const empty = func () => return ""
io const unicode = func () => return "Hi, 世界🙂"
io const length = func () => return Array.length "Hi, 世界🙂"
io const same = func () => return text.equal "世界" "世界"
io const different = func () => return text.equal "é" "é"
io const joined = func () => return text.join ":" #["hi", "世界", "🙂"]
io const built = func (count: U32) => return do:
  let out = text.builder ()
  for index in 0..count:
    out := text.append "x" self
  break text.finish out
io const decimal = func (number: U32) => return text.format number
io const custom = func (number: U32) => return text.format ($Ticket number)
io const fixed = func (value: F32) => return case text.from_f32_fixed 2 value of
  $Just formatted => formatted
  $Nothing => "invalid"
io const bad_precision = func () => return case text.from_f32_fixed 7 1.0 of
  $Nothing => 1
  $Just _ => 0
io const invalid = func (host: U32 -> Array U32 ! {Foreign}) => return do:
  use input <- host 0
  break case text.from_scalars input of
    $Nothing => 0
    $Just _ => 1
io const roundtrip = func (host: Array U32 -> Array U32 ! {Foreign}) => return do:
  use output <- host "Hi, 世界🙂"
  break output
io const assertion = func (host: Array U32 -> U32 ! {Foreign}) => return do:
  let message = text.join "" #["expected ", text.from_u32 42, ", got ", text.from_u32 41]
  use code <- host message
  break code
"###;

#[test]
#[ignore = "Pending text literal capability and Format trait migration"]
fn retained_text_literals_preserve_capability_shapes_after_edits() {
    let project = TempProject::new().unwrap();
    let original = "const words = func value => return if value then \"Hi, 世界🙂\" else \"\"\n";
    project.write("main.sq", MAIN).unwrap();
    project.write("words.sq", original).unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    for (source, expected) in [
        (original, "Hi, 世界🙂false"),
        (
            "const words = func value => return if value then \"x\" else \"\\n\"\n",
            "xfalse",
        ),
        (original, "Hi, 世界🙂false"),
    ] {
        client.update("words.sq", source);
        let built = client.build().unwrap();
        let mut guest = GuestInstance::new(built.wasm()).unwrap();
        assert_eq!(guest.call_text("answer", Unit).unwrap(), expected);
    }
}

fn encode(text: &str) -> AbiValue {
    words(text.chars().map(u32::from))
}

fn decode(value: AbiValue) -> Option<String> {
    let AbiValue::Array(items) = value else {
        return None;
    };
    items
        .into_iter()
        .map(|item| match item {
            U32(cp) => char::from_u32(cp),
            _ => None,
        })
        .collect()
}

#[test]
#[ignore = "Pending text literal capability and Format trait migration"]
fn text_literals_formatting_collections_and_foreign_callbacks() {
    let built = compile_source(SOURCE, &BuildOptions::default()).unwrap();
    built.assert_ok().assert_no_memory_leak();
    let mut guest = GuestInstance::new(built.wasm()).unwrap();
    for (name, expected) in [
        ("empty", ""),
        ("unicode", "Hi, 世界🙂"),
        ("joined", "hi:世界:🙂"),
    ] {
        assert_eq!(guest.call_text(name, Unit).unwrap(), expected);
    }
    assert_eq!(guest.call("length", Unit).unwrap(), U32(7));
    assert_eq!(guest.call("same", Unit).unwrap(), Bool(true));
    assert_eq!(guest.call("different", Unit).unwrap(), Bool(false));
    let text = as_words(guest.call("built", U32(8193)).unwrap());
    assert_eq!(text.len(), 8193);
    assert_eq!((text[0], text[8192]), (120, 120));
    assert!(memory_bytes(&guest) <= 2 * 1024 * 1024);
    for value in [0, 7, 42, u32::MAX] {
        assert_eq!(
            guest.call_text("decimal", U32(value)).unwrap(),
            value.to_string()
        );
        assert_eq!(
            guest.call_text("custom", U32(value)).unwrap(),
            format!("ticket {value}")
        );
    }
    for (value, expected) in [
        (1.25, "1.25"),
        (-2.5, "-2.50"),
        (0.0, "0.00"),
        (f32::INFINITY, "invalid"),
        (f32::NAN, "invalid"),
        (1e30, "invalid"),
    ] {
        assert_eq!(guest.call_text("fixed", F32(value)).unwrap(), expected);
    }
    assert_eq!(guest.call("bad_precision", Unit).unwrap(), U32(1));
    assert_eq!(
        guest
            .call_with_callback("invalid", |input| {
                assert_eq!(input, U32(0));
                Ok(words([0xd800]))
            })
            .unwrap(),
        U32(0)
    );
    let roundtrip = guest
        .call_with_callback("roundtrip", |input| {
            assert_eq!(decode(input).unwrap(), "Hi, 世界🙂");
            Ok(encode("↩️ 世界"))
        })
        .unwrap();
    assert_eq!(decode(roundtrip).unwrap(), "↩️ 世界");
    let messages = Arc::new(Mutex::new(Vec::new()));
    let received = Arc::clone(&messages);
    assert_eq!(
        guest
            .call_with_callback("assertion", move |input| {
                received.lock().unwrap().push(decode(input).unwrap());
                Ok(U32(9))
            })
            .unwrap(),
        U32(9)
    );
    assert_eq!(*messages.lock().unwrap(), ["expected 42, got 41"]);
}

#[test]
fn native_text_packets_preserve_unicode_scalars() {
    let mut guest = super::helpers::guest(
        "io empty (): #[U32] => return #[]
io unicode (host: U32 -> #[U32] ! {Foreign}): #[U32] ! {Foreign} =>
  use text <- host 0
  return text
io invalid (point: U32): #[U32] => return #[point]
",
    );
    assert_eq!(encode(""), words([]));
    assert_eq!(guest.call_text("empty", Unit).unwrap(), "");
    assert_eq!(
        guest
            .call_with_callback("unicode", |value| {
                assert_eq!(value, U32(0));
                Ok(encode("é🙂"))
            })
            .unwrap(),
        words([233, 128578]),
    );
    for point in [0xd800, 0x110000] {
        assert!(
            guest
                .call_text("invalid", U32(point))
                .unwrap_err()
                .to_string()
                .contains("invalid Unicode scalar")
        );
    }
    for item in [AbiValue::I32(-1), F32(1.5)] {
        assert!(decode(AbiValue::Array(vec![item])).is_none());
    }
    assert!(String::from_utf16(&[0xd800]).is_err());
}
