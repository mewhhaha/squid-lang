// The SHA instruction schedule is based on RustCrypto sha1 0.10.7.
// See sha_pair.LICENSE for its copyright and license.

use super::Oid;
use sha1::{Sha1Core, digest::core_api::Block};
use std::arch::x86_64::*;

const INITIAL_STATE: [u32; 5] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0];

pub(super) fn available() -> bool {
    is_x86_feature_detected!("sha")
        && is_x86_feature_detected!("ssse3")
        && is_x86_feature_detected!("sse4.1")
}

struct Message<'a> {
    head: [u8; 64],
    middle: &'a [[u8; 64]],
    tail: [[u8; 64]; 2],
    tail_blocks: usize,
}

impl<'a> Message<'a> {
    fn new(header: &[u8], body: &'a [u8]) -> Self {
        let mut head = [0; 64];
        let (prefix, rest) = head.split_at_mut(header.len());
        prefix.copy_from_slice(header);
        let (first, rest_body) = body.split_at(rest.len());
        rest.copy_from_slice(first);

        let (middle, last) = rest_body.as_chunks::<64>();
        let tail_blocks = if last.len() < 56 { 1 } else { 2 };
        let mut tail = [[0; 64]; 2];
        tail[0][..last.len()].copy_from_slice(last);
        tail[0][last.len()] = 0x80;
        tail[tail_blocks - 1][56..]
            .copy_from_slice(&(((header.len() + body.len()) as u64) * 8).to_be_bytes());
        Self {
            head,
            middle,
            tail,
            tail_blocks,
        }
    }
}

/// Hash the two independent messages using separate SHA-1 states.
/// The caller has checked CPU support and each body has at least 64 bytes.
pub(super) unsafe fn digest_pair(a: (&[u8], &[u8]), b: (&[u8], &[u8])) -> (Oid, Oid) {
    let a = Message::new(a.0, a.1);
    let b = Message::new(b.0, b.1);
    let mut first = INITIAL_STATE;
    let mut second = INITIAL_STATE;
    // The caller checked the required CPU features once for the scan.
    unsafe {
        compress_pair(
            &mut first,
            std::slice::from_ref(&a.head),
            &mut second,
            std::slice::from_ref(&b.head),
        );
        compress_different_lengths(&mut first, a.middle, &mut second, b.middle);
        compress_different_lengths(
            &mut first,
            &a.tail[..a.tail_blocks],
            &mut second,
            &b.tail[..b.tail_blocks],
        );
    }
    (to_digest(first), to_digest(second))
}

fn to_digest(state: [u32; 5]) -> Oid {
    let mut bytes = [0; 20];
    for (dst, word) in bytes.chunks_exact_mut(4).zip(state) {
        dst.copy_from_slice(&word.to_be_bytes());
    }
    bytes
}

unsafe fn compress_different_lengths(
    a: &mut [u32; 5],
    a_blocks: &[[u8; 64]],
    b: &mut [u32; 5],
    b_blocks: &[[u8; 64]],
) {
    let common = a_blocks.len().min(b_blocks.len());
    let (a_paired, a_rest) = a_blocks.split_at(common);
    let (b_paired, b_rest) = b_blocks.split_at(common);
    if common != 0 {
        // The caller checked support for the paired compressor.
        unsafe { compress_pair(a, a_paired, b, b_paired) };
    }
    if !a_rest.is_empty() {
        compress_single(a, a_rest);
    }
    if !b_rest.is_empty() {
        compress_single(b, b_rest);
    }
}

fn compress_single(state: &mut [u32; 5], blocks: &[[u8; 64]]) {
    const {
        assert!(std::mem::size_of::<Block<Sha1Core>>() == 64);
        assert!(std::mem::align_of::<Block<Sha1Core>>() == 1);
    }
    // Both representations are contiguous blocks of 64 initialized bytes.
    let blocks = unsafe { std::slice::from_raw_parts(blocks.as_ptr().cast(), blocks.len()) };
    sha1::compress(state, blocks);
}

#[target_feature(enable = "sha,ssse3,sse4.1")]
unsafe fn compress_pair(
    a: &mut [u32; 5],
    a_blocks: &[[u8; 64]],
    b: &mut [u32; 5],
    b_blocks: &[[u8; 64]],
) {
    debug_assert_eq!(a_blocks.len(), b_blocks.len());
    let reverse = _mm_set_epi64x(0x0001_0203_0405_0607, 0x0809_0a0b_0c0d_0e0f);
    let to_abcd = |state: &[u32; 5]| {
        _mm_set_epi32(
            state[0] as i32,
            state[1] as i32,
            state[2] as i32,
            state[3] as i32,
        )
    };
    let to_e = |state: &[u32; 5]| _mm_set_epi32(state[4] as i32, 0, 0, 0);
    let read = |block: &[u8; 64], lane: usize| {
        // Each load stays within one declared 16-byte lane.
        unsafe {
            _mm_shuffle_epi8(
                _mm_loadu_si128(block.as_ptr().add(16 * lane).cast()),
                reverse,
            )
        }
    };

    let (mut abcd_a, mut e_a) = (to_abcd(a), to_e(a));
    let (mut abcd_b, mut e_b) = (to_abcd(b), to_e(b));
    for (a_block, b_block) in a_blocks.iter().zip(b_blocks) {
        let mut wa = [
            read(a_block, 0),
            read(a_block, 1),
            read(a_block, 2),
            read(a_block, 3),
            _mm_setzero_si128(),
        ];
        let mut wb = [
            read(b_block, 0),
            read(b_block, 1),
            read(b_block, 2),
            read(b_block, 3),
            _mm_setzero_si128(),
        ];
        let (mut a0, mut b0) = (abcd_a, abcd_b);
        let mut a1 = _mm_sha1rnds4_epu32::<0>(a0, _mm_add_epi32(e_a, wa[0]));
        let mut b1 = _mm_sha1rnds4_epu32::<0>(b0, _mm_add_epi32(e_b, wb[0]));

        macro_rules! rounds {
            ($a_src:ident, $a_dst:ident, $b_src:ident, $b_dst:ident, $word:literal, $phase:literal) => {
                $a_dst =
                    _mm_sha1rnds4_epu32::<$phase>($a_src, _mm_sha1nexte_epu32($a_dst, wa[$word]));
                $b_dst =
                    _mm_sha1rnds4_epu32::<$phase>($b_src, _mm_sha1nexte_epu32($b_dst, wb[$word]));
            };
        }
        macro_rules! scheduled {
            ($a_src:ident, $a_dst:ident, $b_src:ident, $b_dst:ident, $word:literal, $phase:literal) => {
                let w0 = ($word + 1) % 5;
                let w1 = ($word + 2) % 5;
                let w2 = ($word + 3) % 5;
                let w3 = ($word + 4) % 5;
                wa[$word] = _mm_sha1msg2_epu32(
                    _mm_xor_si128(_mm_sha1msg1_epu32(wa[w0], wa[w1]), wa[w2]),
                    wa[w3],
                );
                wb[$word] = _mm_sha1msg2_epu32(
                    _mm_xor_si128(_mm_sha1msg1_epu32(wb[w0], wb[w1]), wb[w2]),
                    wb[w3],
                );
                rounds!($a_src, $a_dst, $b_src, $b_dst, $word, $phase);
            };
        }
        rounds!(a1, a0, b1, b0, 1, 0);
        rounds!(a0, a1, b0, b1, 2, 0);
        rounds!(a1, a0, b1, b0, 3, 0);
        scheduled!(a0, a1, b0, b1, 4, 0);
        scheduled!(a1, a0, b1, b0, 0, 1);
        scheduled!(a0, a1, b0, b1, 1, 1);
        scheduled!(a1, a0, b1, b0, 2, 1);
        scheduled!(a0, a1, b0, b1, 3, 1);
        scheduled!(a1, a0, b1, b0, 4, 1);
        scheduled!(a0, a1, b0, b1, 0, 2);
        scheduled!(a1, a0, b1, b0, 1, 2);
        scheduled!(a0, a1, b0, b1, 2, 2);
        scheduled!(a1, a0, b1, b0, 3, 2);
        scheduled!(a0, a1, b0, b1, 4, 2);
        scheduled!(a1, a0, b1, b0, 0, 3);
        scheduled!(a0, a1, b0, b1, 1, 3);
        scheduled!(a1, a0, b1, b0, 2, 3);
        scheduled!(a0, a1, b0, b1, 3, 3);
        scheduled!(a1, a0, b1, b0, 4, 3);

        abcd_a = _mm_add_epi32(abcd_a, a0);
        abcd_b = _mm_add_epi32(abcd_b, b0);
        e_a = _mm_sha1nexte_epu32(a1, e_a);
        e_b = _mm_sha1nexte_epu32(b1, e_b);
    }

    let from_state = |abcd: __m128i, e: __m128i| {
        [
            _mm_extract_epi32::<3>(abcd) as u32,
            _mm_extract_epi32::<2>(abcd) as u32,
            _mm_extract_epi32::<1>(abcd) as u32,
            _mm_extract_epi32::<0>(abcd) as u32,
            _mm_extract_epi32::<3>(e) as u32,
        ]
    };
    *a = from_state(abcd_a, e_a);
    *b = from_state(abcd_b, e_b);
}
