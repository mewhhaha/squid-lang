// Emit the Preview 1 entry point for a single-shot Squid module. ABI 8
// keeps [800,1024) free for scratch. The iovec and its count use 12 bytes.
import std;
import source;

type Code = u8[>..];
let scratch = 800;
let read_count = 808;

fn uleb(c: Code&, var n: i64) {
    while n >= 128 { c.push((n as! u8) | 128); n >>= 7; }
    c.push(n as u8);
}
fn sleb(c: Code&, var n: i64) {
    while n < -64 || n > 63 { c.push((n as! u8) | 128); n >>= 7; }
    c.push((n as! u8) & 127);
}
fn imm(c: Code&, n: i64) { c.push(0x41); sleb(c,n); }
fn invoke(c: Code&, index: i64) { c.push(0x10); uleb(c,index); }
fn local(c: Code&, i: u8) { c.push(0x20); c.push(i); }
fn assign(c: Code&, i: u8) { c.push(0x21); c.push(i); }
fn tee(c: Code&, i: u8) { c.push(0x22); c.push(i); }
fn add_const(c: Code&, n: i64) { imm(c,n); c.push(0x6a); }
fn advance(c: Code&, i: u8, n: i64) { local(c,i); add_const(c,n); assign(c,i); }
fn load32(c: Code&) { c.append("\x28\x02\0"); }
fn store32(c: Code&) { c.append("\x36\x02\0"); }
fn store8(c: Code&, off: u8 = 0) { c.append("\x3a\0"); c.push(off); }
fn begin_loop(c: Code&) { c.append("\x02\x40\x03\x40"); }
fn repeat_loop(c: Code&) { c.append("\x0c\0\x0b\x0b"); }
fn stop_if(c: Code&) { c.append("\x0d\x01"); }
fn when(c: Code&) { c.append("\x04\x40"); }
fn end_block(c: Code&) { c.push(0x0b); }

let raw: u8 = 0;
let len_in: u8 = 1;
let cursor_in: u8 = 2;
let limit: u8 = 3;
let used: u8 = 4;
let packet: u8 = 5;
let ptr: u8 = 6;
let size_out: u8 = 7;
let value: u8 = 8;
let temp: u8 = 9;
let wide: u8 = 10;

struct Entry {
    input: Text, output: Text, target: i64, base: i64, alloc: i64,
    writer: i64, buffered: bool, use_wrapper: bool,
}

fn io_call(c: Code&, fd: i64, index: i64) {
    imm(c,fd); imm(c,scratch); imm(c,1); imm(c,read_count); invoke(c,index);
}

fn write_all(c: Code&, writer: i64) {
    begin_loop(c);
    local(c,size_out); c.push(0x45); stop_if(c);
    imm(c,scratch); local(c,ptr); store32(c);
    imm(c,scratch+4); local(c,size_out); store32(c);
    io_call(c,1,writer); stop_if(c);
    imm(c,read_count); load32(c); tee(c,temp); c.push(0x45); stop_if(c);
    local(c,temp); local(c,size_out); c.push(0x4b); stop_if(c);
    local(c,ptr); local(c,temp); c.push(0x6a); assign(c,ptr);
    local(c,size_out); local(c,temp); c.push(0x6b); assign(c,size_out);
    repeat_loop(c);
}

// Read into the free tail of the arena. Only commit bytes actually read.
// Direct views with no live allocator can grow memory without arena state.
fn read_all(c: Code&, p: Entry, header_bytes: i64) {
    if p.alloc >= 0 { imm(c,0); invoke(c,p.alloc); }
    else { imm(c,p.base); }
    tee(c,raw);
    if header_bytes > 0 { add_const(c,header_bytes); }
    assign(c,cursor_in);
    begin_loop(c);
    c.append("\x3f\0"); imm(c,16); c.push(0x74); tee(c,limit); // page count in bytes
    local(c,cursor_in); c.push(0x4d); when(c); // limit <= cursor
    if p.alloc >= 0 {
        local(c,limit); local(c,raw); c.push(0x6b); add_const(c,16); tee(c,temp);
        local(c,used); c.push(0x6b); invoke(c,p.alloc); c.push(0x1a);
        local(c,temp); assign(c,used);
    } else {
        imm(c,1); c.append("\x40\0"); imm(c,-1); c.push(0x46); when(c);
        c.push(0); end_block(c); // trap on failed growth
    }
    c.append("\x0c\x01"); end_block(c);
    imm(c,scratch); local(c,cursor_in); store32(c);
    imm(c,scratch+4); local(c,limit); local(c,cursor_in); c.push(0x6b); store32(c);
    io_call(c,0,0); stop_if(c);
    imm(c,read_count); load32(c); tee(c,temp); c.push(0x45); stop_if(c);
    local(c,cursor_in); local(c,temp); c.push(0x6a); assign(c,cursor_in);
    if p.buffered { local(c,cursor_in); local(c,limit); c.push(0x49); stop_if(c); }
    repeat_loop(c);
    local(c,cursor_in); local(c,raw); c.push(0x6b); assign(c,len_in);
    if p.alloc >= 0 {
        local(c,len_in); local(c,used); c.push(0x4b); when(c);
        local(c,len_in); local(c,used); c.push(0x6b); invoke(c,p.alloc); c.push(0x1a);
        end_block(c);
    }
    if header_bytes > 0 {
        advance(c,len_in,-header_bytes);
        local(c,raw); local(c,len_in); store32(c);
    }
}

// Decode UTF-8 into a second, aligned U32 buffer. Array packets have a
// length prefix, while a borrowed view takes an element index and count.
fn decode_text(c: Code&, p: Entry, array: bool) {
    local(c,len_in); imm(c,0x3ffffff0); c.push(0x4b); when(c); c.push(0); end_block(c);
    local(c,len_in); imm(c,2); c.push(0x74);
    if array { add_const(c,4); }
    if p.alloc >= 0 { invoke(c,p.alloc); assign(c,packet); }
    else {
        local(c,cursor_in); add_const(c,15); imm(c,-16); c.push(0x71); tee(c,packet);
        c.push(0x6a); tee(c,temp); local(c,packet); c.push(0x49); when(c); c.push(0); end_block(c);
        local(c,temp); local(c,limit); c.push(0x4b); when(c);
        local(c,temp); local(c,limit); c.push(0x6b); add_const(c,65535); imm(c,16); c.push(0x76);
        c.append("\x40\0"); imm(c,-1); c.push(0x46); when(c); c.push(0); end_block(c);
        end_block(c);
    }
    local(c,packet);
    if array { add_const(c,4); }
    assign(c,ptr);
    begin_loop(c);
    local(c,raw); local(c,cursor_in); c.push(0x4f); stop_if(c);
    local(c,raw); c.append("\x2d\0\0"); tee(c,value); imm(c,128); c.push(0x4f); when(c);
    for k in 3 {
        let n = k+2;
        let mask = 255 << (7-n);
        local(c,value); imm(c,mask & 255); c.push(0x71); imm(c,(mask << 1) & 255); c.push(0x46);
        local(c,raw); add_const(c,n); local(c,cursor_in); c.push(0x4d); c.push(0x71); when(c);
        local(c,value); imm(c,255 >> (n+1)); c.push(0x71);
        for j in n-1 {
            imm(c,6); c.push(0x74);
            local(c,raw); c.append("\x2d\0"); c.push((j+1) as u8);
            imm(c,63); c.push(0x71); c.push(0x72);
        }
        assign(c,value); advance(c,raw,n-1);
        c.push(0x05);
    }
    imm(c,0xfffd); assign(c,value);
    for i in 4 { end_block(c); }
    local(c,ptr); local(c,value); store32(c);
    advance(c,ptr,4); advance(c,raw,1); advance(c,size_out,1);
    repeat_loop(c);
    if array { local(c,packet); local(c,size_out); store32(c); local(c,packet); }
    else { local(c,packet); imm(c,2); c.push(0x76); local(c,size_out); }
}

// UTF-8 takes at most four bytes per codepoint. Reuse the consumed packet,
// starting at its length word, leaving room for the final newline.
fn encode_text(c: Code&) {
    local(c,packet); load32(c); assign(c,len_in);
    local(c,packet); assign(c,ptr);
    local(c,packet); add_const(c,4); assign(c,cursor_in);
    begin_loop(c);
    local(c,len_in); c.push(0x45); stop_if(c);
    local(c,cursor_in); load32(c); assign(c,value);
    for k in 4 {
        let n = k+1;
        if n < 4 {
            let limits = [128,2048,65536];
            local(c,value); imm(c,limits[k]); c.push(0x49); when(c);
        }
        for j in n {
            local(c,ptr); local(c,value);
            if j < n-1 { imm(c,6*(n-1-j)); c.push(0x76); }
            if j > 0 { imm(c,63); c.push(0x71); imm(c,128); c.push(0x72); }
            else if n > 1 { imm(c,(255 << (8-n)) & 255); c.push(0x72); }
            store8(c,j as u8);
        }
        advance(c,ptr,n);
        if n < 4 { c.push(0x05); }
    }
    for i in 3 { end_block(c); }
    advance(c,cursor_in,4); advance(c,len_in,-1);
    repeat_loop(c);
    local(c,ptr); imm(c,10); store8(c);
    local(c,ptr); add_const(c,1); local(c,packet); c.push(0x6b); assign(c,size_out);
    local(c,packet); assign(c,ptr);
}

fn decimal(c: Code&, output: Text) {
    let signed = starts_with(output,"I");
    if !ends_with(output,"64") {
        if output == "U8" { imm(c,255); c.push(0x71); }
        if signed { c.push(0xac); } else { c.push(0xad); }
    }
    assign(c,wide);
    if signed {
        local(c,wide); c.append("\x42\0\x53"); tee(c,value); when(c);
        c.append("\x42\0"); local(c,wide); c.push(0x7d); assign(c,wide); end_block(c);
    }
    imm(c,scratch+62); tee(c,ptr); imm(c,10); store8(c);
    c.append("\x03\x40");
    local(c,ptr); add_const(c,-1); tee(c,ptr);
    local(c,wide); c.append("\x42\x0a\x82\xa7"); add_const(c,48); store8(c);
    local(c,wide); c.append("\x42\x0a\x80"); tee(c,wide);
    c.append("\x50\x45\x0d\0\x0b");
    if signed {
        local(c,value); when(c); local(c,ptr); add_const(c,-1); tee(c,ptr);
        imm(c,45); store8(c); end_block(c);
    }
    imm(c,scratch+63); local(c,ptr); c.push(0x6b); assign(c,size_out);
}

fn start_body(p: Entry) -> Code {
    var c: Code = [];
    c.append("\x02\x0a\x7f\x01\x7e");
    if p.input == "Unit" { imm(c,0); }
    else if p.use_wrapper { c.append("\xd0\x6f"); } // ref.null extern, replaced callback ignores its environment
    else if p.input == "Foreign" { imm(c,0); imm(c,0); }
    else {
        let array = starts_with(p.input,"#");
        let text = ends_with(p.input,"U32]");
        var prefix_bytes = 0;
        if array && !text { prefix_bytes = 4; }
        read_all(c,p,prefix_bytes);
        if text { decode_text(c,p,array); }
        else { local(c,raw); if !array { local(c,len_in); } }
    }
    invoke(c,p.target);
    if p.output == "Unit" { c.push(0x1a); }
    else {
        if p.output == "Bool" {
            when(c);
            for b,i in "true\n" { imm(c,scratch+16+i); imm(c,b); store8(c); }
            imm(c,5); assign(c,size_out); c.push(0x05);
            for b,i in "false\n" { imm(c,scratch+16+i); imm(c,b); store8(c); }
            imm(c,6); assign(c,size_out); end_block(c);
            imm(c,scratch+16); assign(c,ptr);
        } else if p.output == "#[U8]" {
            tee(c,packet); load32(c); assign(c,size_out); local(c,packet); add_const(c,4); assign(c,ptr);
        } else if p.output == "#[U32]" { assign(c,packet); encode_text(c); }
        else { decimal(c,p.output); }
        write_all(c,p.writer);
    }
    end_block(c);
    return c;
}

// A streaming callback returns a view into reserved page-zero space below
// the arena counters. The next call reuses it, bounding memory usage.
fn stream_body(buffered: bool) -> Code {
    var c: Code = [];
    c.append("\x01\x01\x7f");
    if buffered { imm(c,scratch+12); load32(c); c.push(0x45); when(c); }
    imm(c,scratch); imm(c,16); store32(c);
    imm(c,scratch+4); imm(c,608); store32(c);
    io_call(c,0,0); c.push(0x45); when(c);
    imm(c,read_count); load32(c); assign(c,2);
    if buffered { imm(c,scratch+12); local(c,2); imm(c,608); c.push(0x49); store32(c); }
    end_block(c);
    if buffered { end_block(c); }
    imm(c,-255); imm(c,1); imm(c,16); local(c,2); end_block(c);
    return c;
}
