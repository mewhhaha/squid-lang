// Deterministic in-place introsort (median-of-3 quicksort + insertion sort + heapsort fallback).
namespace squid_check_source_sort;

struct Range { lo: i64, hi: i64, depth: i64 }

fn insertionSort<C>(lo: i64, hi: i64, context: C) {
    assert(lo <= hi);
    var i = lo + 1;
    while i < hi {
        var j = i;
        while j > lo && context.lessThan(j, j - 1) {
            context.swap(j, j - 1);
            j -= 1;
        }
        i += 1;
    }
}

fn siftDown<C>(lo: i64, start: i64, count: i64, context: C) {
    var root = start;
    while true {
        let left = root * 2 + 1;
        if left >= count { break; }
        var best = left;
        let right = left + 1;
        if right < count && context.lessThan(lo + best, lo + right) {
            best = right;
        }
        if !context.lessThan(lo + root, lo + best) { break; }
        context.swap(lo + root, lo + best);
        root = best;
    }
}

fn heapSort<C>(lo: i64, hi: i64, context: C) {
    assert(lo <= hi);
    let count = hi - lo;
    if count <= 1 { return; }
    var start = count / 2;
    while start > 0 {
        start -= 1;
        siftDown(lo, start, count, context);
    }
    var end = count;
    while end > 1 {
        end -= 1;
        context.swap(lo, lo + end);
        siftDown(lo, 0, end, context);
    }
}

fn partition<C>(lo: i64, hi: i64, context: C) -> i64 {
    let mid = lo + (hi - lo) / 2;
    let last = hi - 1;
    if context.lessThan(mid, lo) { context.swap(mid, lo); }
    if context.lessThan(last, mid) { context.swap(last, mid); }
    if context.lessThan(mid, lo) { context.swap(mid, lo); }
    // Place median-of-three pivot at lo; strict comparisons balance equal keys.
    context.swap(lo, mid);
    var i = lo;
    var j = hi;
    while true {
        i += 1;
        while i < hi && context.lessThan(i, lo) { i += 1; }
        j -= 1;
        while j > lo && context.lessThan(lo, j) { j -= 1; }
        if i >= j { break; }
        context.swap(i, j);
    }
    context.swap(lo, j);
    return j;
}

fn sortContext<C>(a: i64, b: i64, context: C) {
    assert(a <= b);
    let total = b - a;
    if total <= 1 { return; }
    var depth_limit: i64 = 0;
    var n = total;
    while n > 1 {
        n >>= 1;
        depth_limit += 2;
    }
    var stack: Range[64];
    var top: i64 = 0;
    var lo = a;
    var hi = b;
    var depth = depth_limit;
    while true {
        while true {
            let len = hi - lo;
            if len <= 24 {
                insertionSort(lo, hi, context);
                break;
            }
            if depth == 0 {
                heapSort(lo, hi, context);
                break;
            }
            depth -= 1;
            let p = partition(lo, hi, context);
            let left_len = p - lo;
            let right_len = hi - (p + 1);
            if left_len < right_len {
                if right_len > 1 {
                    stack[top] = Range { lo: p + 1, hi: hi, depth: depth };
                    top += 1;
                }
                hi = p;
            } else {
                if left_len > 1 {
                    stack[top] = Range { lo: lo, hi: p, depth: depth };
                    top += 1;
                }
                lo = p + 1;
            }
        }
        if top == 0 { break; }
        top -= 1;
        let next = stack[top];
        lo = next.lo;
        hi = next.hi;
        depth = next.depth;
    }
}
