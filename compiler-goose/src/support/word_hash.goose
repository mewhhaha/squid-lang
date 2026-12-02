// Word-key hashes use GooseHash64's direct word-slice fast path.
import support.goosehash;
fn hash(values:const u64[:])->u64 {
    return squid_support_goosehash::hashWords(values);
}
